import AVFoundation
import SwiftUI

struct CaptureView: View {
    let onCapture: (CapturedPhoto) -> Void

    @Environment(\.dismiss) private var dismiss
    @StateObject private var camera = CameraController()
    @State private var isCapturing = false
    @State private var errorText: String?
    /// The screen stays in portrait; the small controls turn so they read upright when the phone is on its side.
    @State private var turn = HoldDirection.portrait

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            switch camera.status {
            case .starting:
                ProgressView().tint(.white)
            case .running:
                CameraPreview(session: camera.session).ignoresSafeArea()
                viewfinder
            case .denied:
                message(
                    "Camera access is off",
                    "Allow camera access in Settings to photograph meals, or pick a photo from your library instead.",
                    action: ("Open Settings", {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    })
                )
            case .unavailable:
                message("No camera available", "This device has no usable back camera. Pick a photo from your library instead.", action: nil)
            }
        }
        .overlay(alignment: .topLeading) {
            Button { dismiss() } label: {
                Image(systemName: "xmark")
                    .font(.headline)
                    .padding(12)
                    .background(.ultraThinMaterial, in: Circle())
            }
            .tint(.white)
            .rotationEffect(.degrees(turn.screenRotationDegrees))
            .padding()
            .accessibilityLabel("Close camera")
        }
        .onAppear {
            UIDevice.current.beginGeneratingDeviceOrientationNotifications()
            camera.start()
        }
        .onDisappear {
            camera.stop()
            UIDevice.current.endGeneratingDeviceOrientationNotifications()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIDevice.orientationDidChangeNotification)) { _ in
            if let turned = HoldDirection(device: UIDevice.current.orientation) {
                withAnimation(.easeInOut(duration: 0.2)) { turn = turned }
            }
        }
        .statusBarHidden()
    }

    private var viewfinder: some View {
        VStack(spacing: 16) {
            HStack {
                Spacer()
                Label(
                    camera.depthAvailable ? "LiDAR depth on" : "Photo only",
                    systemImage: camera.depthAvailable ? "cube.transparent" : "camera"
                )
                .font(.footnote.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .foregroundStyle(camera.depthAvailable ? Color.green : Color.white)
            }
            .padding()
            if turn != .portrait {
                Label("Landscape photo", systemImage: "rectangle.landscape.rotate")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .rotationEffect(.degrees(turn.screenRotationDegrees))
                    .padding(.top, 40)
            }

            Spacer()

            if let errorText {
                Text(errorText)
                    .font(.footnote)
                    .padding(10)
                    .background(.red.opacity(0.85), in: RoundedRectangle(cornerRadius: 10))
            }
            Text(camera.depthAvailable
                 ? "Hold the phone 30–50 cm above the plate, with the whole plate and some table in view."
                 : "Get the whole plate in view. Including a fork or your hand helps with scale.")
                .font(.footnote)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
                .padding(.horizontal, 24)

            Button(action: takePhoto) {
                ZStack {
                    Circle().stroke(.white, lineWidth: 4).frame(width: 78, height: 78)
                    Circle().fill(.white).frame(width: 64, height: 64)
                    if isCapturing { ProgressView().tint(.black) }
                }
            }
            .disabled(isCapturing)
            .accessibilityLabel("Take photo")
            .padding(.bottom, 28)
        }
        .foregroundStyle(.white)
    }

    private func message(_ title: String, _ detail: String, action: (String, () -> Void)?) -> some View {
        VStack(spacing: 12) {
            Image(systemName: "camera.fill").font(.largeTitle)
            Text(title).font(.title3.weight(.semibold))
            Text(detail).font(.subheadline).multilineTextAlignment(.center).opacity(0.8)
            if let action {
                Button(action.0, action: action.1).buttonStyle(.borderedProminent)
            }
        }
        .foregroundStyle(.white)
        .padding(32)
    }

    private func takePhoto() {
        isCapturing = true
        errorText = nil
        Task {
            do {
                let photo = try await camera.capture()
                onCapture(photo)
            } catch {
                errorText = error.localizedDescription
            }
            isCapturing = false
        }
    }
}

struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession

    final class PreviewView: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var previewLayer: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    func makeUIView(context: Context) -> PreviewView {
        let view = PreviewView()
        view.previewLayer.session = session
        view.previewLayer.videoGravity = .resizeAspectFill
        return view
    }

    func updateUIView(_ uiView: PreviewView, context: Context) {}
}
