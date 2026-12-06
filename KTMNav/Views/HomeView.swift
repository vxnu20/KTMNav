import SwiftUI
import CoreLocation

/// Start screen: bike connection status at a glance, and the way into navigation.
struct HomeView: View {
    @EnvironmentObject var bike: BikeConnection
    @EnvironmentObject var nav: NavigationEngine
    @EnvironmentObject var saved: SavedRoutesStore
    @State private var showRide = false

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ConnectionCard()

                VStack(spacing: 0) {
                    StatusRow(icon: "antenna.radiowaves.left.and.right", title: "Bluetooth",
                              value: bluetoothText, ok: bike.state != .bluetoothOff && bike.state != .unauthorized)
                    Divider().padding(.leading, 52)
                    StatusRow(icon: "location.fill", title: "Location",
                              value: locationText, ok: locationOK)
                    Divider().padding(.leading, 52)
                    StatusRow(icon: "arrow.triangle.2.circlepath", title: "Auto-reconnect",
                              value: bike.savedBikeID == nil ? "No bike saved" : "On", ok: bike.savedBikeID != nil)
                }
                .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))

                if nav.isNavigating {
                    NavigationLink { RideView() } label: { ActiveRouteCard() }
                        .buttonStyle(.plain)
                }

                NavigationLink {
                    RideView()
                } label: {
                    Label(nav.isNavigating ? "Resume Navigation" : "Navigate",
                          systemImage: nav.isNavigating ? "location.north.line.fill" : "map.fill")
                        .font(.title3.bold())
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.roundedRectangle(radius: 16))

                if let last = saved.lastSaved, !nav.isNavigating {
                    LastSavedRouteCard(route: last) {
                        nav.navigate(to: last)
                        showRide = true
                    }
                }

                NavigationLink {
                    SavedRoutesView()
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "bookmark")
                            .frame(width: 28)
                            .foregroundStyle(.orange)
                        Text("Saved Routes")
                        Spacer()
                        Text("\(saved.routes.count)").foregroundStyle(.secondary)
                        Image(systemName: "chevron.right")
                            .font(.footnote.bold())
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 14)
                    .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if !bike.isAuthenticated {
                    Text("You can navigate without the bike. Directions appear on the dash once it connects.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding()
        }
        .navigationTitle("KTM Nav")
        .navigationDestination(isPresented: $showRide) { RideView() }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { SettingsView() } label: { Image(systemName: "gearshape") }
            }
        }
    }

    private var bluetoothText: String {
        switch bike.state {
        case .bluetoothOff: return "Off"
        case .unauthorized: return "Not allowed"
        default: return "On"
        }
    }

    private var locationOK: Bool {
        ![.notDetermined, .denied, .restricted].contains(nav.authorization)
    }

    private var locationText: String {
        switch nav.authorization {
        case .notDetermined: return "Not asked yet"
        case .denied, .restricted: return "Not allowed"
        default: return nav.position == nil ? "Waiting for GPS" : "Ready"
        }
    }
}

// MARK: - Connection card

struct ConnectionCard: View {
    @EnvironmentObject var bike: BikeConnection

    var body: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(color.opacity(0.15))
                    .frame(width: 96, height: 96)
                Image(systemName: icon)
                    .font(.system(size: 40, weight: .semibold))
                    .foregroundStyle(color)
                    .symbolEffect(.pulse, isActive: isBusy)
            }

            VStack(spacing: 4) {
                Text(title).font(.title2.bold())
                Text(subtitle)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }

            action
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 24)
        .padding(.horizontal)
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 20))
    }

    @ViewBuilder private var action: some View {
        switch bike.state {
        case .idle where bike.savedBikeID == nil, .scanning:
            NavigationLink("Pair your bike") { BikePairingView() }
                .buttonStyle(.bordered)
        case .idle:
            Button("Reconnect") { bike.reconnectSaved() }
                .buttonStyle(.bordered)
        case .connecting, .handshaking:
            Button("Cancel", role: .cancel) { bike.disconnect() }
                .buttonStyle(.bordered)
        case .authenticated, .bluetoothOff, .unauthorized:
            EmptyView()
        }
    }

    private var isBusy: Bool {
        [.connecting, .handshaking, .scanning].contains(bike.state)
    }

    private var color: Color {
        switch bike.state {
        case .authenticated: return .green
        case .connecting, .handshaking, .scanning: return .orange
        case .idle: return .secondary
        case .bluetoothOff, .unauthorized: return .red
        }
    }

    private var icon: String {
        switch bike.state {
        case .authenticated: return "checkmark.circle.fill"
        case .connecting, .handshaking, .scanning: return "antenna.radiowaves.left.and.right"
        case .idle: return "bicycle"
        case .bluetoothOff, .unauthorized: return "exclamationmark.triangle.fill"
        }
    }

    private var title: String {
        switch bike.state {
        case .authenticated: return "Dash Connected"
        case .handshaking: return "Handshaking…"
        case .connecting: return "Waiting for Bike"
        case .scanning: return "Scanning…"
        case .idle: return bike.savedBikeID == nil ? "No Bike Paired" : "Disconnected"
        case .bluetoothOff: return "Bluetooth Is Off"
        case .unauthorized: return "Bluetooth Not Allowed"
        }
    }

    private var subtitle: String {
        let name = bike.displayName ?? "your bike"
        switch bike.state {
        case .authenticated: return "Connected to \(name)"
        case .handshaking: return "Securing the link with \(name). Confirm on the dash if it asks."
        case .connecting: return "Switch the ignition on. It connects automatically."
        case .scanning: return "Looking for nearby KTM / Husqvarna dashes"
        case .idle: return bike.savedBikeID == nil ? "Pair once and it reconnects on every ride." : "\(name) is not connected."
        case .bluetoothOff: return "Turn on Bluetooth in Control Center."
        case .unauthorized: return "Allow Bluetooth for KTM Nav in Settings."
        }
    }
}

// MARK: - Pieces

struct StatusRow: View {
    let icon: String
    let title: String
    let value: String
    let ok: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .frame(width: 28)
                .foregroundStyle(.orange)
            Text(title)
            Spacer()
            Text(value).foregroundStyle(.secondary)
            Image(systemName: ok ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                .foregroundStyle(ok ? .green : .orange)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 14)
    }
}

struct ActiveRouteCard: View {
    @EnvironmentObject var nav: NavigationEngine

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: TurnGlyph.symbol(for: nav.nextIcon))
                .font(.system(size: 30, weight: .bold))
                .frame(width: 44)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(DashFormatter.distance(nav.distanceToNext)) · \(nav.nextInstruction)")
                    .font(.headline)
                    .lineLimit(1)
                Text("\(nav.destination?.name ?? "Destination") · ETA \(nav.eta.map { DashFormatter.eta($0) } ?? "--")")
                    .font(.subheadline)
                    .opacity(0.85)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
        }
        .padding()
        .foregroundStyle(.white)
        .background(Color.orange.gradient, in: RoundedRectangle(cornerRadius: 16))
    }
}
