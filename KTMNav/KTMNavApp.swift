import SwiftUI

@main
struct KTMNavApp: App {
    @StateObject private var bike = BikeConnection()
    @StateObject private var nav = NavigationEngine()
    @StateObject private var savedRoutes = SavedRoutesStore()
    @AppStorage(AppTheme.storageKey) private var theme: AppTheme = .system

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(bike)
                .environmentObject(nav)
                .environmentObject(savedRoutes)
                .onAppear {
                    nav.attach(bike: bike)
                    nav.requestLocation()
                }
                .tint(.orange)
                .preferredColorScheme(theme.colorScheme)
        }
    }
}

enum AppTheme: String, CaseIterable, Identifiable {
    case system, light, dark

    static let storageKey = "appTheme"
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

struct RootView: View {
    var body: some View {
        NavigationStack {
            HomeView()
        }
    }
}
