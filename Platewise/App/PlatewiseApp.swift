import SwiftData
import SwiftUI

@main
struct PlatewiseApp: App {
    var body: some Scene {
        WindowGroup {
            RootView()
        }
        .modelContainer(for: Meal.self)
    }
}

struct RootView: View {
    /// `-startTab settings` (or `trends`) opens on that tab, for screenshots. Debug builds only.
    @State private var tab = Tab(rawValue: LaunchFlags.string("startTab") ?? "") ?? .today
    /// Set when the web app asks for a LiDAR photo.
    @State private var webCapture: WebCaptureRequest?

    enum Tab: String { case today, trends, settings }

    var body: some View {
        TabView(selection: $tab) {
            TodayView(openSettings: { tab = .settings })
                .tabItem { Label("Today", systemImage: "fork.knife") }
                .tag(Tab.today)
            TrendsView()
                .tabItem { Label("Trends", systemImage: "chart.bar.fill") }
                .tag(Tab.trends)
            NavigationStack { SettingsView() }
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(Tab.settings)
        }
        .task { await HealthSync.shared.refreshAccessIfEnabled() }
        .onOpenURL { url in
            if let request = WebCaptureRequest(url: url) { webCapture = request }
        }
        .fullScreenCover(item: $webCapture) { request in
            WebCaptureView(request: request)
        }
        .alert("Couldn't Save", isPresented: saveFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(SaveFailures.shared.message ?? "")
        }
    }

    private var saveFailed: Binding<Bool> {
        Binding(get: { SaveFailures.shared.message != nil }, set: { if !$0 { SaveFailures.shared.message = nil } })
    }
}
