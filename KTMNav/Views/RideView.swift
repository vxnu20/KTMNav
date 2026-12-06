import SwiftUI
import MapKit

struct RideView: View {
    @EnvironmentObject var nav: NavigationEngine
    @EnvironmentObject var bike: BikeConnection
    @State private var camera: MapCameraPosition = .userLocation(followsHeading: false, fallback: .automatic)
    @State private var showSearch = false

    var body: some View {
        ZStack(alignment: .top) {
            Map(position: $camera) {
                UserAnnotation()
                if nav.isSimulating, let p = nav.position {
                    Annotation("Simulated", coordinate: p.coordinate) {
                        Image(systemName: "location.north.circle.fill")
                            .font(.title)
                            .foregroundStyle(.white, .orange)
                            .rotationEffect(.degrees(p.course >= 0 ? p.course : 0))
                    }
                }
                if let route = nav.route {
                    MapPolyline(route.polyline)
                        .stroke(.orange, lineWidth: 7)
                }
                if nav.isChoosingRoute {
                    // Unselected first so the selected route draws on top.
                    ForEach(Array(nav.routeOptions.enumerated()).filter { $0.offset != nav.selectedOption }, id: \.offset) { item in
                        MapPolyline(item.element.polyline)
                            .stroke(.gray.opacity(0.8), lineWidth: 6)
                    }
                    if nav.routeOptions.indices.contains(nav.selectedOption) {
                        MapPolyline(nav.routeOptions[nav.selectedOption].polyline)
                            .stroke(.orange, lineWidth: 8)
                    }
                    ForEach(Array(nav.routeOptions.enumerated()), id: \.offset) { item in
                        Annotation("", coordinate: item.element.polyline.midpoint) {
                            Button { nav.selectedOption = item.offset } label: {
                                Text(RouteText.duration(item.element.expectedTravelTime))
                                    .font(.caption.bold())
                                    .padding(.horizontal, 8).padding(.vertical, 4)
                                    .foregroundStyle(item.offset == nav.selectedOption ? .white : .primary)
                                    .background(item.offset == nav.selectedOption ? Color.orange : Color(.systemBackground),
                                                in: Capsule())
                                    .shadow(radius: 2)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
                if let dest = nav.destination {
                    Marker(dest.name ?? "Destination", systemImage: "flag.checkered", coordinate: dest.placemark.coordinate)
                        .tint(.orange)
                }
            }
            .mapControls {
                MapUserLocationButton()
                MapCompass()
            }
            .ignoresSafeArea(edges: .bottom)

            VStack(spacing: 8) {
                BikeStatusPill()
                if nav.isNavigating || nav.arrived {
                    GuidanceCard()
                }
                Spacer()
                bottomBar
            }
            .padding()
        }
        .navigationTitle(nav.isNavigating ? (nav.destination?.name ?? "Navigating") : "Navigate")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showSearch) {
            SearchView { item in
                showSearch = false
                nav.navigate(to: item)
            }
            .presentationDetents([.large])
        }
        .alert("Navigation", isPresented: Binding(
            get: { nav.errorMessage != nil },
            set: { if !$0 { nav.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(nav.errorMessage ?? "")
        }
        .onChange(of: nav.routeOptions.count) { _, count in
            if count > 0 { fitRouteOptions() }
        }
        .onAppear {
            if nav.isChoosingRoute { fitRouteOptions() }
        }
        .onChange(of: nav.isNavigating) { _, navigating in
            if navigating { camera = .userLocation(followsHeading: true, fallback: .automatic) }
        }
        .onChange(of: nav.isSimulating) { _, sim in
            if sim, let p = nav.position {
                camera = .camera(MapCamera(centerCoordinate: p.coordinate, distance: 1200))
            }
        }
        .onChange(of: nav.position) { _, p in
            guard nav.isSimulating, let p else { return }
            camera = .camera(MapCamera(centerCoordinate: p.coordinate, distance: 1200, heading: max(p.course, 0)))
        }
    }

    private func fitRouteOptions() {
        let rect = nav.routeOptions.map(\.polyline.boundingMapRect).reduce(MKMapRect.null) { $0.union($1) }
        guard !rect.isNull else { return }
        let padX = rect.size.width * 0.15, padY = rect.size.height * 0.35
        camera = .rect(rect.insetBy(dx: -padX, dy: -padY))
    }

    @ViewBuilder private var bottomBar: some View {
        if nav.isChoosingRoute {
            RouteOptionsPanel()
        } else if nav.isNavigating {
            HStack(spacing: 16) {
                VStack(alignment: .leading) {
                    Text(nav.eta.map { DashFormatter.eta($0) } ?? "--")
                        .font(.title2.bold())
                    Text(DashFormatter.distance(nav.remaining))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button {
                    nav.isSimulating ? nav.stopSimulation() : nav.startSimulation()
                } label: {
                    Image(systemName: nav.isSimulating ? "pause.fill" : "play.fill")
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.bordered)
                Button(role: .destructive) { nav.stop() } label: {
                    Text("End").bold().frame(minWidth: 50)
                }
                .buttonStyle(.borderedProminent)
                .tint(.red)
            }
            .padding()
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18))
        } else {
            Button { showSearch = true } label: {
                Label(nav.isCalculating ? "Calculating route…" : "Where to?", systemImage: "magnifyingglass")
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .disabled(nav.isCalculating)
        }
    }
}

struct GuidanceCard: View {
    @EnvironmentObject var nav: NavigationEngine

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: TurnGlyph.symbol(for: nav.nextIcon))
                .font(.system(size: 44, weight: .bold))
                .frame(width: 60)
            VStack(alignment: .leading, spacing: 2) {
                Text(DashFormatter.distance(nav.distanceToNext))
                    .font(.largeTitle.bold())
                Text(nav.nextInstruction)
                    .font(.headline)
                    .lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding()
        .foregroundStyle(.white)
        .background(Color.orange.gradient, in: RoundedRectangle(cornerRadius: 18))
    }
}

struct BikeStatusPill: View {
    @EnvironmentObject var bike: BikeConnection

    var body: some View {
        HStack(spacing: 6) {
            Circle().fill(color).frame(width: 9, height: 9)
            Text(text).font(.caption.bold())
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.ultraThinMaterial, in: Capsule())
        .frame(maxWidth: .infinity, alignment: .trailing)
    }

    private var color: Color {
        switch bike.state {
        case .authenticated: return .green
        case .connecting, .handshaking, .scanning: return .yellow
        default: return .red
        }
    }

    private var text: String {
        switch bike.state {
        case .authenticated: return "Dash connected"
        case .handshaking: return "Handshaking…"
        case .connecting: return "Waiting for bike…"
        case .scanning: return "Scanning…"
        case .bluetoothOff: return "Bluetooth off"
        case .unauthorized: return "Bluetooth not allowed"
        case .idle: return bike.savedBikeID == nil ? "No bike paired" : "Bike disconnected"
        }
    }
}

// MARK: - Route choice

struct RouteOptionsPanel: View {
    @EnvironmentObject var nav: NavigationEngine
    @EnvironmentObject var saved: SavedRoutesStore
    @State private var showSaveAlert = false
    @State private var saveName = ""

    private var selectedRoute: MKRoute? {
        nav.routeOptions.indices.contains(nav.selectedOption) ? nav.routeOptions[nav.selectedOption] : nil
    }
    private var destinationName: String { nav.destination?.name ?? "Destination" }
    private var isSaved: Bool {
        selectedRoute.map { saved.contains(route: $0, destinationName: destinationName) } ?? false
    }

    var body: some View {
        VStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                if let opened = nav.openedSavedRoute {
                    Label(opened.name, systemImage: "bookmark.fill")
                        .font(.subheadline.bold())
                        .foregroundStyle(.orange)
                        .lineLimit(1)
                }
                Text("\(nav.routeOptions.count) route\(nav.routeOptions.count == 1 ? "" : "s") to \(destinationName)")
                    .font(.headline)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            ScrollView {
                VStack(spacing: 8) {
                    ForEach(Array(nav.routeOptions.enumerated()), id: \.offset) { item in
                        RouteOptionRow(route: item.element, index: item.offset,
                                       fastest: item.element.expectedTravelTime == nav.routeOptions.map(\.expectedTravelTime).min(),
                                       selected: item.offset == nav.selectedOption)
                            .onTapGesture { nav.selectedOption = item.offset }
                    }
                }
            }
            .frame(maxHeight: 210)
            .fixedSize(horizontal: false, vertical: true)

            HStack {
                Button("Cancel") { nav.stop() }
                    .buttonStyle(.bordered)
                Button {
                    saveName = nav.openedSavedRoute?.name ?? destinationName
                    showSaveAlert = true
                } label: {
                    Label(isSaved ? "Saved" : "Save", systemImage: isSaved ? "bookmark.fill" : "bookmark")
                }
                .buttonStyle(.bordered)
                .disabled(isSaved || selectedRoute == nil)
                Button {
                    nav.startNavigation()
                } label: {
                    Label("Start", systemImage: "location.north.fill")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18))
        .alert("Save route", isPresented: $showSaveAlert) {
            TextField("Name", text: $saveName)
                .textInputAutocapitalization(.words)
            Button("Save") { save() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Saves the selected route to \(destinationName) so you can start it again from Home.")
        }
    }

    private func save() {
        guard let route = selectedRoute else { return }
        let trimmed = saveName.trimmingCharacters(in: .whitespacesAndNewlines)
        saved.add(SavedRoute(name: trimmed.isEmpty ? destinationName : trimmed,
                             destinationName: destinationName, route: route))
        AppLog.log("Routes", "Saved route \"\(trimmed)\" via \(route.name)")
    }
}

struct RouteOptionRow: View {
    let route: MKRoute
    let index: Int
    let fastest: Bool
    let selected: Bool

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                .font(.title3)
                .foregroundStyle(selected ? .orange : .secondary)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(RouteText.duration(route.expectedTravelTime)).font(.headline)
                    Text(DashFormatter.distance(route.distance)).foregroundStyle(.secondary)
                }
                Text(route.name.isEmpty ? "Route \(index + 1)" : "via \(route.name)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if fastest { Tag(text: "Fastest", color: .green) }
                    if route.hasTolls { Tag(text: "Tolls", color: .orange) }
                    if route.hasHighways { Tag(text: "Highways", color: .blue) }
                }
            }
            Spacer(minLength: 0)
        }
        .padding(10)
        .background(selected ? Color.orange.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(selected ? Color.orange : Color.secondary.opacity(0.3)))
        .contentShape(Rectangle())
    }
}

private struct Tag: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 6).padding(.vertical, 2)
            .foregroundStyle(color)
            .background(color.opacity(0.15), in: Capsule())
    }
}

enum RouteText {
    static func duration(_ t: TimeInterval) -> String {
        let mins = Int((t / 60).rounded())
        if mins < 60 { return "\(mins) min" }
        return "\(mins / 60) h \(mins % 60) min"
    }
}

extension MKPolyline {
    /// Point halfway through the polyline's vertices, for placing a label on it.
    var midpoint: CLLocationCoordinate2D {
        let pts = coordinates
        return pts.isEmpty ? coordinate : pts[pts.count / 2]
    }
}
