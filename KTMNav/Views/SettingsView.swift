import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var bike: BikeConnection
    @AppStorage(AppTheme.storageKey) private var theme: AppTheme = .system

    var body: some View {
        Form {
            Section("Bike") {
                NavigationLink {
                    BikePairingView()
                } label: {
                    LabeledContent("Bike & Pairing", value: bike.displayName ?? (bike.savedBikeID == nil ? "Not paired" : "Saved"))
                }
                Toggle("Left-hand traffic roundabouts", isOn: $bike.leftHandTraffic)
            }

            Section {
                Picker("Theme", selection: $theme) {
                    ForEach(AppTheme.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            } header: {
                Text("Appearance")
            }

            Section {
                NavigationLink { DashTestView() } label: {
                    Label("Dash Test", systemImage: "gauge.with.dots.needle.33percent")
                }
                NavigationLink { LogView() } label: {
                    Label("Connection Log", systemImage: "doc.text.magnifyingglass")
                }
            } header: {
                Text("Testing")
            } footer: {
                Text("Send test arrows and messages to the dash, and see each step of the Bluetooth handshake.")
            }

            Section("About") {
                LabeledContent("Version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "-")
                LabeledContent("Maps", value: "Apple Maps")
            }
        }
        .navigationTitle("Settings")
    }
}
