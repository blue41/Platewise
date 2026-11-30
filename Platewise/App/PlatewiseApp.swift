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
    @State private var tab = Tab.today

    enum Tab { case today, trends, settings }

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
    }
}
