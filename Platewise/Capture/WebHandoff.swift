import SwiftUI
import UIKit

/// A request from the Platewise web app, which can't reach LiDAR from Safari,
/// to take a photo here with LiDAR and send it back:
/// `platewise://capture?return=https%3A%2F%2Fexample.com%2Fplatewise%2F%3Fhandoff%3Dlog`
struct WebCaptureRequest: Identifiable, Equatable {
    let id = UUID()
    let returnURL: URL

    var host: String { returnURL.host() ?? returnURL.absoluteString }

    /// Only https pages, or a page on this device during development, can ask.
    init?(url: URL) {
        guard url.scheme?.lowercased() == "platewise", url.host() == "capture",
              let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "return" })?.value,
              let target = URL(string: value),
              let scheme = target.scheme?.lowercased(),
              let host = target.host(), !host.isEmpty else { return nil }
        let local = host == "localhost" || host == "127.0.0.1"
        guard scheme == "https" || (scheme == "http" && local) else { return nil }
        returnURL = target
    }
}

enum WebHandoff {
    private struct Payload: Encodable {
        let v = 1
        /// Base64 JPEG, upright, at most 1280 px on its long side.
        let photo: String
        let geometry: PortionGeometry?
    }

    /// The page to go back to, with the photo and measurements after `#lidar=`
    /// as base64url JSON. Browsers never send what follows `#` to a server.
    static func returnURL(for request: WebCaptureRequest, photo: CapturedPhoto) -> URL? {
        guard let jpeg = photo.image.jpegData(maxLongEdge: 1280, quality: 0.6),
              let json = try? JSONEncoder().encode(Payload(photo: jpeg.base64EncodedString(), geometry: photo.geometry)) else { return nil }
        let encoded = json.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        var components = URLComponents(url: request.returnURL, resolvingAgainstBaseURL: false)
        components?.fragment = nil
        guard let base = components?.url?.absoluteString else { return nil }
        return URL(string: base + "#lidar=" + encoded)
    }
}

/// The camera, opened for the web app. Says which site the photo goes back to.
struct WebCaptureView: View {
    let request: WebCaptureRequest

    @Environment(\.dismiss) private var dismiss
    @State private var failed = false

    var body: some View {
        CaptureView { photo in
            guard let url = WebHandoff.returnURL(for: request, photo: photo) else {
                failed = true
                return
            }
            UIApplication.shared.open(url)
            dismiss()
        }
        .overlay(alignment: .top) {
            Text("For Platewise on \(request.host). The photo and its LiDAR measurements go back there.")
                .font(.footnote)
                .multilineTextAlignment(.center)
                .padding(10)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 10))
                .padding(.top, 64)
                .padding(.horizontal, 64)
                .allowsHitTesting(false)
        }
        .alert("Couldn't Prepare the Photo", isPresented: $failed) {
            Button("OK", role: .cancel) { dismiss() }
        } message: {
            Text("Try again, or take the photo in the web app instead.")
        }
    }
}
