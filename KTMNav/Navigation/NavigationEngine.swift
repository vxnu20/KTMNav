import Foundation
import CoreLocation
import MapKit

/// Turn-by-turn engine on Apple Maps routing (MapKit, no API key): computes a
/// route, tracks the rider along it from GPS, reroutes when off course, and
/// feeds the dash through `BikeConnection.show(_:)`.
final class NavigationEngine: NSObject, ObservableObject {

    // MARK: Published UI state

    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published private(set) var position: CLLocation?
    @Published private(set) var route: MKRoute?
    @Published private(set) var destination: MKMapItem?
    @Published private(set) var isNavigating = false
    @Published private(set) var isCalculating = false
    @Published private(set) var isSimulating = false
    @Published private(set) var nextInstruction = ""
    @Published private(set) var nextIcon: UInt8 = BccuProtocol.TurnIcon.goStraight.rawValue
    @Published private(set) var distanceToNext: Double = 0
    @Published private(set) var remaining: Double = 0
    @Published private(set) var eta: Date?
    @Published private(set) var arrived = false
    @Published var errorMessage: String?

    /// Alternatives offered before starting; the rider picks one.
    @Published private(set) var routeOptions: [MKRoute] = []
    @Published var selectedOption = 0
    var isChoosingRoute: Bool { !routeOptions.isEmpty && !isNavigating }
    /// Set when the options were requested for a saved route (shown in the panel).
    @Published private(set) var openedSavedRoute: SavedRoute?

    /// Simulator speed in m/s (~43 km/h).
    var simulationSpeed: Double = 12

    weak var bike: BikeConnection?

    // MARK: Internals

    private let locationManager = CLLocationManager()
    private var track: RouteTrack?
    private var lastSegment: Int?
    private var offRouteCount = 0
    private var lastReroute = Date.distantPast
    private var simTimer: Timer?
    private var simAlong: Double = 0
    private var arrivalWork: DispatchWorkItem?
    /// Path of a saved route being reopened: used to preselect the closest fresh option.
    private var preferredPath: [CLLocationCoordinate2D]?

    private let offRouteMetres: Double = 50
    private let arriveMetres: Double = 25
    private let passedManeuverMetres: Double = 8

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.activityType = .automotiveNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        authorization = locationManager.authorizationStatus
    }

    func attach(bike: BikeConnection) {
        self.bike = bike
    }

    func requestLocation() {
        if locationManager.authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        }
        locationManager.startUpdatingLocation()
    }

    // MARK: Routing

    /// Fetch route options to the destination; the rider then picks one and starts.
    func navigate(to item: MKMapItem) {
        stop()
        destination = item
        calculateRoute(isReroute: false)
    }

    /// Reopen a saved route: fetch fresh options from here and preselect the one
    /// that best follows the saved path (Apple Maps can't replay an exact path).
    func navigate(to saved: SavedRoute) {
        stop()
        openedSavedRoute = saved
        preferredPath = saved.pathCoordinates
        destination = saved.mapItem
        calculateRoute(isReroute: false)
    }

    func startNavigation() {
        guard routeOptions.indices.contains(selectedOption) else { return }
        apply(routeOptions[selectedOption])
        routeOptions = []
    }

    func stop() {
        let wasGuiding = isNavigating || arrived
        stopSimulation()
        arrivalWork?.cancel()
        isNavigating = false
        isCalculating = false
        routeOptions = []
        selectedOption = 0
        openedSavedRoute = nil
        preferredPath = nil
        route = nil
        track = nil
        destination = nil
        arrived = false
        lastSegment = nil
        nextInstruction = ""
        setBackgroundLocation(false)
        if wasGuiding { bike?.show(nil) }
    }

    private func calculateRoute(isReroute: Bool) {
        guard let destination else { return }
        guard let from = position else {
            errorMessage = "Waiting for your GPS position…"
            return
        }
        isCalculating = true
        lastReroute = Date()
        let req = MKDirections.Request()
        req.source = MKMapItem(placemark: MKPlacemark(coordinate: from.coordinate))
        req.destination = destination
        req.transportType = .automobile
        // Offer choices up front; a reroute mid-ride just takes the best one.
        req.requestsAlternateRoutes = !isReroute
        if isReroute { bike?.showBanner("Rerouting", icon: .rerouting, seconds: 3) }

        MKDirections(request: req).calculate { [weak self] response, error in
            guard let self, self.destination === destination else { return }
            self.isCalculating = false
            guard let routes = response?.routes, let best = routes.first else {
                if !isReroute {
                    self.errorMessage = error?.localizedDescription ?? "No route found"
                    self.destination = nil // don't keep retrying; the rider can search again
                }
                AppLog.log("Nav", "!! Routing failed: \(error?.localizedDescription ?? "no route")")
                return
            }
            if isReroute {
                self.apply(best)
            } else {
                AppLog.log("Nav", "\(routes.count) route option(s)")
                if let path = self.preferredPath {
                    self.selectedOption = RouteMatcher.bestMatch(for: path, in: routes)
                    AppLog.log("Nav", "Saved route matched to option \(self.selectedOption + 1)")
                } else {
                    self.selectedOption = 0
                }
                self.routeOptions = routes
            }
        }
    }

    private func apply(_ r: MKRoute) {
        let lht = bike?.leftHandTraffic ?? false
        route = r
        track = RouteTrack(route: r, leftHandTraffic: lht)
        lastSegment = nil
        offRouteCount = 0
        isNavigating = true
        setBackgroundLocation(true)
        AppLog.log("Nav", "Route \"\(r.name)\": \(Int(r.distance)) m, \(track?.maneuvers.count ?? 0) maneuvers")
        for m in track?.maneuvers ?? [] {
            AppLog.log("Nav", "  @\(Int(m.along)) m icon=\(m.icon) \"\(m.instruction)\"")
        }
        if let p = position { update(with: p) }
    }

    private func setBackgroundLocation(_ on: Bool) {
        #if os(iOS)
        locationManager.allowsBackgroundLocationUpdates = on
        locationManager.showsBackgroundLocationIndicator = on
        #endif
        locationManager.pausesLocationUpdatesAutomatically = !on
    }

    // MARK: Tracking

    private func update(with location: CLLocation) {
        guard isNavigating, let track, !arrived else { return }
        guard let fix = track.project(location.coordinate, hint: lastSegment) else { return }
        lastSegment = fix.segment

        // Off-route detection (ignore poor GPS fixes).
        if fix.offset > max(offRouteMetres, location.horizontalAccuracy * 1.5) {
            offRouteCount += 1
            if offRouteCount >= 3, Date().timeIntervalSince(lastReroute) > 12, !isSimulating {
                AppLog.log("Nav", "Off route by \(Int(fix.offset)) m - rerouting")
                calculateRoute(isReroute: true)
                return
            }
        } else {
            offRouteCount = 0
        }

        let rem = max(track.total - fix.along, 0)
        remaining = rem
        let fraction = track.total > 0 ? rem / track.total : 0
        eta = Date().addingTimeInterval(track.expectedTravelTime * fraction)

        let next = track.maneuvers.first { $0.along > fix.along + passedManeuverMetres } ?? track.maneuvers.last
        guard let next else { return }
        nextInstruction = next.instruction
        nextIcon = next.icon
        distanceToNext = max(next.along - fix.along, 0)

        if rem < arriveMetres {
            didArrive()
            return
        }

        bike?.show(DashGuidance(
            icon: next.icon,
            distance: DashFormatter.distance(distanceToNext),
            road: next.road,
            eta: eta.map(DashFormatter.eta) ?? "",
            remaining: DashFormatter.distance(rem)
        ))
    }

    private func didArrive() {
        arrived = true
        nextInstruction = "You have arrived"
        nextIcon = BccuProtocol.TurnIcon.end.rawValue
        distanceToNext = 0
        AppLog.log("Nav", "Arrived")
        stopSimulation()
        bike?.show(DashGuidance(icon: BccuProtocol.TurnIcon.end.rawValue, distance: "0 m",
                                road: "You have arrived", eta: "", remaining: ""))
        bike?.showBanner("Arrived", icon: .targetReached, seconds: 6)
        let work = DispatchWorkItem { [weak self] in self?.stop() }
        arrivalWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
    }

    // MARK: Simulation (bench-test the dash without riding)

    func startSimulation() {
        guard let track, isNavigating else { return }
        isSimulating = true
        simAlong = lastSegment.map { track.cumulative[$0] } ?? 0
        simTimer?.invalidate()
        simTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self, let track = self.track else { return }
            self.simAlong += self.simulationSpeed
            let (c, course) = track.point(atAlong: self.simAlong)
            let loc = CLLocation(coordinate: c, altitude: 0, horizontalAccuracy: 5, verticalAccuracy: 5,
                                 course: course, speed: self.simulationSpeed, timestamp: Date())
            self.position = loc
            self.update(with: loc)
        }
    }

    func stopSimulation() {
        simTimer?.invalidate()
        simTimer = nil
        isSimulating = false
    }
}

extension NavigationEngine: CLLocationManagerDelegate {

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        authorization = manager.authorizationStatus
        if ![.notDetermined, .denied, .restricted].contains(authorization) {
            manager.startUpdatingLocation()
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard !isSimulating, let loc = locations.last, loc.horizontalAccuracy >= 0 else { return }
        position = loc
        if destination != nil, track == nil, routeOptions.isEmpty, !isCalculating, !arrived,
           Date().timeIntervalSince(lastReroute) > 10 {
            errorMessage = nil
            calculateRoute(isReroute: false)
        }
        update(with: loc)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        AppLog.log("Nav", "Location error: \(error.localizedDescription)")
    }
}
