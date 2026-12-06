import SwiftUI

/// Scan, pair, reconnect or forget the bike. Pushed from Home or Settings.
struct BikePairingView: View {
    @EnvironmentObject var bike: BikeConnection
    @State private var showRename = false
    @State private var draftName = ""

    var body: some View {
        List {
            Section("Status") {
                LabeledContent("Dash", value: stateText)
                if bike.savedBikeID != nil {
                    Button {
                        draftName = bike.nickname ?? ""
                        showRename = true
                    } label: {
                        LabeledContent {
                            HStack(spacing: 6) {
                                Text(bike.displayName ?? "Saved bike")
                                Image(systemName: "pencil")
                            }
                        } label: {
                            Text("Name").foregroundStyle(.primary)
                        }
                    }
                    if bike.nickname != nil, let btName = bike.bikeName {
                        LabeledContent("Bluetooth name", value: btName)
                    }
                    if bike.state == .idle {
                        Button("Reconnect") { bike.reconnectSaved() }
                    } else if bike.state != .bluetoothOff {
                        Button("Disconnect") { bike.disconnect() }
                    }
                    Button("Forget this bike", role: .destructive) { bike.forgetBike() }
                }
            }

            Section {
                if bike.state == .scanning {
                    HStack { ProgressView(); Text("Scanning…").padding(.leading, 6) }
                    Button("Stop scanning") { bike.stopScan() }
                } else {
                    Button("Scan for bike") { bike.startScan() }
                        .disabled(bike.state == .bluetoothOff || bike.state == .unauthorized)
                }
                ForEach(bike.discovered) { d in
                    Button { bike.connect(to: d.id) } label: {
                        HStack {
                            Image(systemName: d.looksLikeBike ? "bicycle.circle.fill" : "dot.radiowaves.left.and.right")
                                .foregroundStyle(d.looksLikeBike ? .orange : .secondary)
                            Text(d.name).foregroundStyle(.primary)
                            Spacer()
                            Text("\(d.rssi) dBm").font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            } header: {
                Text("Pair")
            } footer: {
                Text("Turn the ignition on and open the dash's Bluetooth menu → add device. Pick your bike (usually named KTMxxxx), accept the iOS pairing prompt, then confirm on the dash. Later rides reconnect automatically.")
            }

            if !bike.lastButtons.isEmpty {
                Section("Handlebar") {
                    Text(bike.lastButtons.map { "\($0)".uppercased() }.sorted().joined(separator: " + "))
                }
            }
        }
        .navigationTitle("Bike & Pairing")
        .alert("Name your bike", isPresented: $showRename) {
            TextField(bike.bikeName ?? "My Duke", text: $draftName)
                .textInputAutocapitalization(.words)
            Button("Save") { bike.setNickname(draftName) }
            if bike.nickname != nil {
                Button("Use Bluetooth name", role: .destructive) { bike.setNickname(nil) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Shown in the app instead of \(bike.bikeName ?? "the Bluetooth name").")
        }
        .onDisappear { bike.stopScan() }
    }

    private var stateText: String {
        switch bike.state {
        case .authenticated: return "Connected ✓"
        case .handshaking: return "Handshaking…"
        case .connecting: return "Waiting for bike…"
        case .scanning: return "Scanning"
        case .idle: return "Disconnected"
        case .bluetoothOff: return "Bluetooth off"
        case .unauthorized: return "Bluetooth permission denied"
        }
    }
}
