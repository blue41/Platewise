import SwiftUI

/// Point the camera at a menu (or open a picture of one) and a photo of the
/// dish appears over the line being pointed at.
struct MenuLensView: View {
    let source: MenuSource

    @Environment(\.dismiss) private var dismiss
    @State private var model: MenuLensModel
    @StateObject private var camera = MenuFrameSource()
    /// The anchored camera, used whenever the device supports ARKit world tracking.
    @StateObject private var ar = MenuARSource()
    private let usesAR = MenuARSource.isSupported
    @State private var viewSize = CGSize.zero
    /// Where the user is pointing on a still picture. The camera always points at the centre.
    @State private var pointer: CGPoint?
    @State private var detail: MenuDish?

    init(source: MenuSource) {
        self.source = source
        if case .demo = source {
            _model = State(initialValue: MenuLensModel(isDemo: true))
        } else {
            _model = State(initialValue: MenuLensModel(isDemo: false))
        }
    }

    private var isLive: Bool {
        if case .camera = source { return true }
        return false
    }

    private var stillImage: UIImage? {
        switch source {
        case .camera: return nil
        case let .photo(image): return image
        case .demo: return DemoMenu.image
        }
    }

    private var focusPoint: CGPoint {
        isLive ? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2) : (pointer ?? CGPoint(x: viewSize.width / 2, y: viewSize.height / 2))
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { proxy in
                ZStack(alignment: .topLeading) {
                    background
                        .frame(width: proxy.size.width, height: proxy.size.height)
                    overlay(in: proxy.size)
                }
                .contentShape(Rectangle())
                .gesture(isLive ? nil : DragGesture(minimumDistance: 0).onChanged { pointer = $0.location })
                .onAppear {
                    viewSize = proxy.size
                    ar.viewportSize = proxy.size
                }
                .onChange(of: proxy.size) { _, size in
                    viewSize = size
                    ar.viewportSize = size
                }
            }
            .ignoresSafeArea()
            controls
        }
        .statusBarHidden()
        .onChange(of: model.lines) { _, _ in refocus() }
        .onChange(of: model.dishes) { _, dishes in
            ar.dishes = dishes
            refocus()
        }
        .onChange(of: ar.boxes) { _, _ in refocus() }
        .onChange(of: pointer) { _, _ in refocus() }
        .onChange(of: viewSize) { _, _ in refocus() }
        .task { await begin() }
        .onDisappear {
            camera.stop()
            ar.stop()
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            // The screen stays in portrait; only the reading direction and the card turn.
            guard isLive, let turned = HoldDirection(device: UIDevice.current.orientation) else { return }
            ar.deviceTurned(to: turned)
            camera.deviceTurned(to: turned)
        }
        .sheet(item: $detail) { dish in
            DishDetailView(dish: dish, state: model.photos.state(for: dish))
        }
    }

    // MARK: Picture and overlay

    @ViewBuilder
    private var background: some View {
        if let stillImage {
            Image(uiImage: stillImage).resizable().scaledToFit()
        } else if usesAR {
            switch ar.status {
            case .starting:
                ProgressView().tint(.white)
            case .running:
                ARCameraView(session: ar.session)
            case .denied:
                notice("Camera access is off", "Allow camera access in Settings to point at a menu, or choose a photo of one instead.")
            case .unsupported:
                notice("Tracking isn't available", "The camera could not start tracking. Choose a photo of a menu instead.")
            }
        } else {
            switch camera.status {
            case .starting:
                ProgressView().tint(.white)
            case .running:
                CameraPreview(session: camera.session)
            case .denied:
                notice("Camera access is off", "Allow camera access in Settings to point at a menu, or choose a photo of one instead.")
            case .unavailable:
                notice("No camera available", "This device has no usable back camera. Choose a photo of a menu instead.")
            }
        }
    }

    private func overlay(in size: CGSize) -> some View {
        let boxes = liveBoxes ?? model.viewBoxes(viewSize: size, fill: isLive)
        return ZStack(alignment: .topLeading) {
            ForEach(model.dishes) { dish in
                if let box = boxes[dish.id] {
                    let focused = dish.id == model.focusedID
                    RoundedRectangle(cornerRadius: 5)
                        .stroke(focused ? Color.accentColor : Color.white.opacity(0.75), lineWidth: focused ? 3 : 1.5)
                        .background(RoundedRectangle(cornerRadius: 5).fill(Color.accentColor.opacity(focused ? 0.18 : 0.06)))
                        .frame(width: box.width + 10, height: box.height + 8)
                        .position(x: box.midX, y: box.midY)
                }
            }
            if model.phase == .ready {
                Image(systemName: isLive ? "plus.viewfinder" : "hand.point.up.left.fill")
                    .font(isLive ? .title : .title3)
                    .foregroundStyle(.white)
                    .shadow(radius: 3)
                    .position(focusPoint)
                    .allowsHitTesting(false)
            }
            if let dish = model.focusedDish, let box = boxes[dish.id] {
                card(for: dish, near: box, in: size)
            }
        }
        .animation(.easeOut(duration: 0.15), value: model.focusedID)
    }

    /// Pinned boxes from ARKit, already in the view's coordinates; nil when the text is being followed instead.
    private var liveBoxes: [String: CGRect]? { isLive && usesAR ? ar.boxes : nil }

    private var cameraRunning: Bool { usesAR ? ar.status == .running : camera.status == .running }

    /// Which way up the menu is being read; still pictures are always upright.
    private var direction: HoldDirection {
        isLive ? (usesAR ? ar.direction : camera.direction) : .portrait
    }

    /// Where the card's centre goes: on the side of the line that is "above" it
    /// for the reader when there is room, otherwise on the other side.
    private func cardCentre(near box: CGRect, in size: CGSize, width: CGFloat) -> CGPoint {
        let half = Self.cardHeight / 2, gap: CGFloat = 14
        switch direction {
        case .portrait:
            let above = box.minY - half - gap
            let y = above - half > 110 ? above : box.maxY + half + gap
            return CGPoint(x: min(max(box.midX, width / 2 + 12), size.width - width / 2 - 12), y: y)
        case .landscapeLeft, .landscapeRight:
            // Turned a quarter: the card's long side runs up the screen.
            let right = box.maxX + half + gap, left = box.minX - half - gap
            let preferRight = direction == .landscapeLeft
            let fitsRight = right + half <= size.width - 8, fitsLeft = left - half >= 8
            let x = preferRight ? (fitsRight || !fitsLeft ? right : left) : (fitsLeft || !fitsRight ? left : right)
            return CGPoint(x: x, y: min(max(box.midY, width / 2 + 12), size.height - width / 2 - 12))
        }
    }

    private static let cardHeight: CGFloat = 116

    private func card(for dish: MenuDish, near box: CGRect, in size: CGSize) -> some View {
        let width = min(340, (direction == .portrait ? size.width : size.height) - 24)
        let centre = cardCentre(near: box, in: size, width: width)
        return Button { detail = dish } label: {
            HStack(spacing: 12) {
                DishThumbnail(state: model.photos.state(for: dish))
                    .frame(width: 92, height: 92)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                VStack(alignment: .leading, spacing: 4) {
                    Text(dish.name).font(.headline).lineLimit(2)
                    Text(dish.description).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.right").font(.footnote).foregroundStyle(.tertiary)
            }
            .padding(12)
            .frame(width: width, height: Self.cardHeight)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
        }
        .buttonStyle(.plain)
        .rotationEffect(.degrees(direction.screenRotationDegrees))
        .position(centre)
        .accessibilityIdentifier("dishCard")
    }

    private func notice(_ title: String, _ detail: String) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "menucard").font(.largeTitle)
            Text(title).font(.title3.weight(.semibold))
            Text(detail).font(.subheadline).multilineTextAlignment(.center).opacity(0.8)
        }
        .foregroundStyle(.white)
        .padding(32)
    }

    // MARK: Controls

    private var controls: some View {
        VStack {
            HStack {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.headline).padding(12).background(.ultraThinMaterial, in: Circle())
                }
                .tint(.white)
                .accessibilityLabel("Close Menu Lens")
                Spacer()
                if model.isDemo { Tag(text: "Sample menu", tint: .purple).padding(6).background(.ultraThinMaterial, in: Capsule()) }
            }
            .padding()
            Spacer()
            // Nothing to read without a picture: the camera's own message says why.
            if !isLive || cameraRunning {
                status
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
            }
        }
    }

    @ViewBuilder
    private var status: some View {
        switch model.phase {
        case .looking:
            VStack(spacing: 8) {
                Text(model.lines.isEmpty ? "Looking for text…" : "\(model.lines.count) lines of text in view")
                    .font(.subheadline)
                Button("Read Menu") { Task { await model.readMenu() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.lines.count < 2)
                Text("Hold the menu flat and sharp. Its text, not the picture, is sent to Claude to find the dishes.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
        case .reading:
            HStack(spacing: 10) {
                ProgressView()
                Text("Reading the menu…").font(.subheadline)
            }
        case .ready:
            HStack {
                Text(readyText)
                    .font(.subheadline)
                Spacer()
                if isLive { Button("Read Again") { model.reset() }.font(.subheadline) }
            }
        case let .failed(message):
            VStack(spacing: 8) {
                Label(message, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.red)
                Button("Try Again") {
                    model.reset()
                    if !isLive { Task { await model.readMenu() } }
                }
            }
        }
    }

    private var readyText: String {
        guard isLive else { return "Touch a dish to see it. \(model.dishes.count) found." }
        guard usesAR else { return "Hover the viewfinder over a dish. \(model.dishes.count) found." }
        return "Hover the viewfinder over a dish. \(ar.pinnedCount) of \(model.dishes.count) pinned in place."
    }

    // MARK: Flow

    private func begin() async {
        UIDevice.current.beginGeneratingDeviceOrientationNotifications()
        if let stillImage {
            var found = await MenuTextReader.lines(in: stillImage)
            if found.lines.isEmpty, model.isDemo {
                // Text recognition gave nothing; the demo knows where it drew each line.
                found = (DemoMenu.drawnLines, DemoMenu.imageSize)
            }
            model.update(lines: found.lines, imageSize: found.size)
            // The picture was chosen on purpose, so it is read straight away.
            await model.readMenu()
        } else if usesAR {
            ar.onLines = { lines, size in model.update(lines: lines, imageSize: size) }
            ar.start()
        } else {
            camera.onLines = { lines, size in model.update(lines: lines, imageSize: size) }
            camera.start()
        }
    }

    private func refocus() {
        guard model.phase == .ready, viewSize != .zero else { return }
        if let liveBoxes {
            model.focus(at: focusPoint, in: liveBoxes)
        } else {
            model.focus(at: focusPoint, viewSize: viewSize, fill: isLive)
        }
    }
}

/// The dish photo, a spinner while it loads, or a plain placeholder when there is none.
private struct DishThumbnail: View {
    let state: DishPhotoStore.State

    var body: some View {
        switch state {
        case .loading:
            Color(.tertiarySystemFill).overlay(ProgressView())
        case let .found(image, _):
            Image(uiImage: image).resizable().scaledToFill()
        case .none:
            Color(.tertiarySystemFill).overlay(
                VStack(spacing: 4) {
                    Image(systemName: "fork.knife")
                    Text("No photo").font(.caption2)
                }
                .foregroundStyle(.secondary)
            )
        }
    }
}

/// The larger view: the photo, what the dish is, and who to credit for the picture.
private struct DishDetailView: View {
    let dish: MenuDish
    let state: DishPhotoStore.State
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if case let .found(image, photo) = state {
                    Section {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFit()
                            .frame(maxWidth: .infinity, maxHeight: 360)
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.black)
                    } footer: {
                        Text("A typical photo of \(photo.title) from Wikipedia. It is not this restaurant's dish, which may look different.")
                    }
                }
                Section {
                    Text(dish.name).font(.title3.weight(.semibold))
                    if !dish.description.isEmpty { Text(dish.description) }
                    LabeledContent("On the menu", value: dish.lineText).font(.subheadline)
                }
                switch state {
                case let .found(_, photo):
                    Section("Photo credit") {
                        if !photo.artist.isEmpty { LabeledContent("By", value: photo.artist) }
                        if !photo.license.isEmpty { LabeledContent("Licence", value: photo.license) }
                        Link("View on Wikimedia Commons", destination: photo.pageURL)
                    }
                case .loading:
                    Section { ProgressView() }
                case .none:
                    Section {
                        Label("No photo was found for this dish.", systemImage: "photo")
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("Dish")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
