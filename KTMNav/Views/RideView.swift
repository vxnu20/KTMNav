import SwiftUI
import MapKit

struct RideView: View {
    @EnvironmentObject var nav: NavigationEngine
    @EnvironmentObject var bike: BikeConnection
    @State private var camera: MapCameraPosition = .userLocation(followsHeading: false, fallback: .automatic)
    @State private var showSearch = false
    /// Camera tracks the rider while navigating; panning/zooming turns it off
    /// until "Re-centre" is tapped.
    @State private var following = true
    // Follow-camera state, ported from the reference app's navigation camera.
    /// Map rotation in degrees, kept unwrapped (e.g. 365) so a turn through north
    /// animates the short way instead of spinning round.
    @State private var bearing: Double = 0
    @State private var smoothSpeed: Double = 0
    @State private var lastFollowTime: Date?

    var body: some View {
        ZStack(alignment: .top) {
            MapReader { proxy in
            Map(position: $camera) {
                UserAnnotation()
                if let route = nav.route {
                    ForEach(Array(route.polylines.enumerated()), id: \.offset) { leg in
                        MapPolyline(leg.element)
                            .stroke(.orange, lineWidth: 7)
                    }
                }
                if nav.isChoosingRoute {
                    // Unselected first so the selected route draws on top.
                    ForEach(optionLines(selected: false)) { line in
                        MapPolyline(line.polyline)
                            .stroke(.gray.opacity(0.8), lineWidth: 6)
                    }
                    ForEach(optionLines(selected: true)) { line in
                        MapPolyline(line.polyline)
                            .stroke(.orange, lineWidth: 8)
                    }
                    ForEach(Array(nav.routeOptions.enumerated()), id: \.offset) { item in
                        Annotation("", coordinate: item.element.labelCoordinate) {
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
                ForEach(Array(nav.waypoints.enumerated()), id: \.element.id) { item in
                    let passed = nav.isNavigating && item.offset < nav.nextWaypointIndex
                    if item.element.isVia {
                        // Via point: a small dot; tap it to remove it while choosing a route.
                        Annotation("", coordinate: item.element.coordinate) {
                            Button { nav.removeWaypoint(item.element.id) } label: {
                                Circle()
                                    .fill(.white)
                                    .frame(width: 16, height: 16)
                                    .overlay(Circle().stroke(passed ? Color.gray : Color.orange, lineWidth: 4))
                                    .frame(width: 36, height: 36)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(nav.isNavigating)
                        }
                    } else {
                        Marker(item.element.name,
                               monogram: Text("\(nav.stopNumber(item.offset))"),
                               coordinate: item.element.coordinate)
                            .tint(passed ? .gray : .blue)
                    }
                }
                if let dest = nav.destination {
                    Marker(dest.name ?? "Destination", systemImage: "flag.checkered", coordinate: dest.placemark.coordinate)
                        .tint(.orange)
                }
            }
            // Apple's live traffic layer, 3D buildings where Apple has them.
            .mapStyle(.standard(elevation: .realistic, pointsOfInterest: .all, showsTraffic: true))
            .mapControls {
                MapUserLocationButton()
                MapCompass()
            }
            .simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { _ in stopFollowing() })
            .simultaneousGesture(MagnifyGesture().onChanged { _ in stopFollowing() })
            .simultaneousGesture(RotateGesture().onChanged { _ in stopFollowing() })
            // Long-press while choosing a route: add a via point there.
            .simultaneousGesture(
                LongPressGesture(minimumDuration: 0.5)
                    .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: .local))
                    .onEnded { value in
                        guard nav.isChoosingRoute, !nav.isCalculating,
                              case .second(true, let drag?) = value,
                              let coordinate = proxy.convert(drag.location, from: .local) else { return }
                        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                        nav.addViaPoint(at: coordinate)
                    }
            )
            .ignoresSafeArea(edges: .bottom)
            }

            VStack(spacing: 8) {
                BikeStatusPill()
                if nav.isNavigating || nav.arrived {
                    GuidanceCard()
                }
                Spacer()
                if nav.isNavigating && !following {
                    Button {
                        following = true
                        resetFollowSmoothing()
                        followRider(animated: true)
                    } label: {
                        Label("Re-centre", systemImage: "location.north.line.fill")
                            .font(.subheadline.bold())
                    }
                    .buttonStyle(.borderedProminent)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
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
            following = true
            resetFollowSmoothing()
            if navigating {
                followRider(animated: false)
            } else {
                // Like the reference: back to a flat, north-up map when navigation ends.
                bearing = 0
                if let p = nav.position {
                    withAnimation(.easeInOut(duration: 0.45)) {
                        camera = .camera(MapCamera(centerCoordinate: p.coordinate, distance: 1200, heading: 0, pitch: 0))
                    }
                } else {
                    camera = .userLocation(followsHeading: false, fallback: .automatic)
                }
            }
        }
        .onChange(of: nav.position) { _, _ in
            guard nav.isNavigating, following else { return }
            followRider(animated: true)
        }
        .onChange(of: nav.compassHeading) { _, _ in
            // The compass only matters while GPS has no course (stopped / very slow).
            guard nav.isNavigating, following, (nav.position?.course ?? -1) < 0 else { return }
            followRider(animated: true)
        }
    }

    private func stopFollowing() {
        if nav.isNavigating && following { following = false }
    }

    private func resetFollowSmoothing() {
        lastFollowTime = nil
        smoothSpeed = max(0, nav.position?.speed ?? 0)
    }

    /// Navigation camera, as in the reference app: direction of travel up, 55° tilt,
    /// zoomed out as speed rises (zoom 17.5 standing still -> 15.2 at 108 km/h and above).
    /// Rotation source in the reference's order: GPS course, else compass, else keep
    /// the current angle. The reference smooths every frame (~0.14 s time constant);
    /// here each update animates over 0.45 s, which looks the same.
    private func followRider(animated: Bool) {
        guard let p = nav.position else {
            camera = .userLocation(followsHeading: false, fallback: .automatic)
            return
        }

        if let target = p.course >= 0 ? p.course : nav.compassHeading {
            let current = (bearing.truncatingRemainder(dividingBy: 360) + 360).truncatingRemainder(dividingBy: 360)
            var delta = target - current
            while delta > 180 { delta -= 360 }
            while delta < -180 { delta += 360 }
            bearing += delta
        }

        let now = Date()
        let speed = max(0, p.speed)
        if let last = lastFollowTime {
            let dt = min(max(now.timeIntervalSince(last), 0.001), 2)
            smoothSpeed += (speed - smoothSpeed) * (1 - exp(-dt / 0.6))
        } else {
            smoothSpeed = speed
        }
        lastFollowTime = now

        let zoom = 17.5 - min(1, smoothSpeed / 30) * 2.3
        // ~430 m from the rider at zoom 17.5, doubling for each zoom level out.
        let distance = 430 * pow(2, 17.5 - zoom)
        let cam = MapCamera(centerCoordinate: p.coordinate, distance: distance, heading: bearing, pitch: 55)
        if animated {
            withAnimation(.easeOut(duration: 0.45)) { camera = .camera(cam) }
        } else {
            camera = .camera(cam)
        }
    }

    private struct OptionLine: Identifiable {
        let id: String
        let polyline: MKPolyline
    }

    /// Every leg of the selected (or of every unselected) route option.
    private func optionLines(selected: Bool) -> [OptionLine] {
        nav.routeOptions.enumerated()
            .filter { ($0.offset == nav.selectedOption) == selected }
            .flatMap { option in
                option.element.polylines.enumerated().map {
                    OptionLine(id: "\(option.offset)-\($0.offset)", polyline: $0.element)
                }
            }
    }

    private func fitRouteOptions() {
        let rect = nav.routeOptions.map(\.boundingMapRect).reduce(MKMapRect.null) { $0.union($1) }
        guard !rect.isNull else { return }
        let padX = rect.size.width * 0.15, padY = rect.size.height * 0.35
        camera = .rect(rect.insetBy(dx: -padX, dy: -padY))
    }

    @ViewBuilder private var bottomBar: some View {
        if nav.isChoosingRoute {
            RouteOptionsPanel()
        } else if nav.isNavigating {
            VStack(spacing: 10) {
                if let stop = nav.nextStop, let stopIndex = nav.nextStopIndex {
                    HStack(spacing: 8) {
                        Image(systemName: "\(nav.stopNumber(stopIndex)).circle.fill")
                            .foregroundStyle(.blue)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Next stop").font(.caption).foregroundStyle(.secondary)
                            Text(stop.name)
                                .font(.subheadline.bold())
                                .lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        if let d = nav.distanceToNextStop {
                            Text(DashFormatter.remaining(d))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        Button("Skip") { nav.skipNextStop() }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                    }
                    Divider()
                }
                HStack(spacing: 16) {
                    VStack(alignment: .leading) {
                        Text(nav.eta.map { DashFormatter.eta($0) } ?? "--")
                            .font(.title2.bold())
                        Text(DashFormatter.remaining(nav.remaining))
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) { nav.stop() } label: {
                        Text("End").bold().frame(minWidth: 50)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }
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
    @State private var showAddStop = false
    @State private var showEditStops = false

    private var selectedRoute: TripRoute? {
        nav.routeOptions.indices.contains(nav.selectedOption) ? nav.routeOptions[nav.selectedOption] : nil
    }
    private var destinationName: String { nav.destination?.name ?? "Destination" }
    private var isSaved: Bool {
        selectedRoute.map { saved.contains(route: $0, destinationName: destinationName, waypointCount: nav.waypoints.count) } ?? false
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
            stopsBar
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
        .sheet(isPresented: $showAddStop) {
            SearchView(title: "Add a stop") { item in
                showAddStop = false
                nav.addStop(item)
            }
            .presentationDetents([.large])
        }
        .sheet(isPresented: $showEditStops) {
            EditStopsView()
                .presentationDetents([.medium, .large])
        }
    }

    /// Stops and via points on the way: add a stop, or reorder / remove them.
    private var stopsBar: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                if nav.waypoints.isEmpty {
                    Text("No stops").font(.subheadline).foregroundStyle(.secondary)
                } else {
                    Button { showEditStops = true } label: {
                        Label(waypointSummary, systemImage: "mappin.and.ellipse")
                            .font(.subheadline)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                Spacer()
                Button { showAddStop = true } label: {
                    Label("Add stop", systemImage: "plus")
                        .font(.subheadline)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
            Text("Long-press the map to route through a point.")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var waypointSummary: String {
        var parts: [String] = []
        if nav.stopCount > 0 { parts.append("\(nav.stopCount) stop\(nav.stopCount == 1 ? "" : "s")") }
        if nav.viaCount > 0 { parts.append("\(nav.viaCount) via") }
        return parts.joined(separator: " · ")
    }

    private func save() {
        guard let route = selectedRoute else { return }
        let trimmed = saveName.trimmingCharacters(in: .whitespacesAndNewlines)
        saved.add(SavedRoute(name: trimmed.isEmpty ? destinationName : trimmed,
                             destinationName: destinationName, route: route, waypoints: nav.waypoints))
        AppLog.log("Routes", "Saved route \"\(trimmed)\" via \(route.name)")
    }
}

/// Reorder (drag) and remove (swipe) the planned stops and via points.
struct EditStopsView: View {
    @EnvironmentObject var nav: NavigationEngine
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(nav.waypoints.enumerated()), id: \.element.id) { item in
                    Label {
                        Text(item.element.name)
                    } icon: {
                        if item.element.isVia {
                            Image(systemName: "smallcircle.filled.circle").foregroundStyle(.orange)
                        } else {
                            Image(systemName: "\(nav.stopNumber(item.offset)).circle.fill").foregroundStyle(.blue)
                        }
                    }
                }
                .onMove { nav.moveWaypoints(from: $0, to: $1) }
                .onDelete { nav.removeWaypoints(at: $0) }
                if let dest = nav.destination {
                    Label(dest.name ?? "Destination", systemImage: "flag.checkered")
                        .foregroundStyle(.secondary)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Stops and via points")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onChange(of: nav.waypoints.count) { _, count in
                if count == 0 { dismiss() }
            }
        }
    }
}

struct RouteOptionRow: View {
    let route: TripRoute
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
                    Text(DashFormatter.remaining(route.distance)).foregroundStyle(.secondary)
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
