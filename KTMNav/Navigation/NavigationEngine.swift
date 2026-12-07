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
    /// Compass heading (true north, else magnetic), only updated while navigating.
    /// The map uses it only when GPS has no course (stopped or very slow).
    @Published private(set) var compassHeading: Double?
    @Published private(set) var route: MKRoute?
    @Published private(set) var destination: MKMapItem?
    @Published private(set) var isNavigating = false
    @Published private(set) var isCalculating = false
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

    weak var bike: BikeConnection?

    // MARK: Internals

    private let locationManager = CLLocationManager()
    private let liveActivity = LiveActivityController()
    private var track: RouteTrack?
    private var lastSegment: Int?
    /// Index into `track.maneuvers` of the turn shown on the dash. Sticky: it only
    /// moves forward once the rider is `advancePastMetres` beyond that turn, so GPS
    /// noise at an intersection can't flip the dash between this turn and the next.
    private var targetIndex = 0
    /// Distance-to-turn smoothing: lowest distance seen for the current target.
    private var smoothedTarget = -1
    private var minTurnDistance = 0.0
    private var offRouteCount = 0
    private var lastReroute = Date.distantPast
    private var arrivalWork: DispatchWorkItem?
    /// Path of a saved route being reopened: used to preselect the closest fresh option.
    private var preferredPath: [CLLocationCoordinate2D]?

    private let offRouteMetres: Double = 50
    private let arriveMetres: Double = 25
    /// GPS fixes worse than this (tunnels, flyovers, tall buildings) or older than
    /// `maxFixAge` don't move the rider along the route; guidance holds instead.
    private let maxFixAccuracyMetres: Double = 40
    private let maxFixAge: TimeInterval = 5
    /// Advance to the next turn only once this far past the current one.
    private let advancePastMetres: Double = 25
    /// Distance-to-turn may only grow by more than this (a missed turn), not by GPS drift.
    private let jitterToleranceMetres: Double = 25

    override init() {
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBestForNavigation
        locationManager.activityType = .automotiveNavigation
        locationManager.distanceFilter = kCLDistanceFilterNone
        locationManager.headingFilter = 2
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
        resetTarget()
        nextInstruction = ""
        setBackgroundLocation(false)
        liveActivity.end()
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
        if isReroute {
            // Old-route guidance would be wrong from here on: hold the dash on
            // "Rerouting" until the new route arrives (update() pauses meanwhile).
            nextInstruction = "Rerouting…"
            bike?.show(DashGuidance(icon: nextIcon, distance: "", road: "Rerouting...",
                                    eta: eta.map(DashFormatter.eta) ?? "",
                                    remaining: DashFormatter.remaining(remaining)))
            bike?.showBanner("Rerouting", icon: .rerouting, seconds: 3)
            liveActivity.update(liveState(symbol: "arrow.triangle.2.circlepath", distance: "",
                                          instruction: "Rerouting…", rerouting: true))
        }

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
        resetTarget()
        offRouteCount = 0
        isNavigating = true
        setBackgroundLocation(true)
        AppLog.log("Nav", "Route \"\(r.name)\": \(Int(r.distance)) m, \(track?.maneuvers.count ?? 0) maneuvers")
        for m in track?.maneuvers ?? [] {
            AppLog.log("Nav", "  @\(Int(m.along)) m icon=\(m.icon) \"\(m.instruction)\"")
        }
        if let first = track?.maneuvers.first {
            liveActivity.start(destination: destination?.name ?? "Destination",
                               state: liveState(symbol: TurnGlyph.symbol(for: first.icon),
                                                distance: DashFormatter.distance(first.along),
                                                instruction: first.instruction))
        }
        if let p = position { update(with: p) }
    }

    private func setBackgroundLocation(_ on: Bool) {
        if on, CLLocationManager.headingAvailable() {
            locationManager.startUpdatingHeading()
        } else {
            locationManager.stopUpdatingHeading()
            compassHeading = nil
        }
        #if os(iOS)
        locationManager.allowsBackgroundLocationUpdates = on
        locationManager.showsBackgroundLocationIndicator = on
        #endif
        locationManager.pausesLocationUpdatesAutomatically = !on
    }

    // MARK: Tracking

    private func resetTarget() {
        targetIndex = 0
        smoothedTarget = -1
        minTurnDistance = 0
    }

    private func update(with location: CLLocation) {
        // While a reroute is being calculated the old route is wrong: hold the dash.
        guard isNavigating, let track, !arrived, !isCalculating else { return }
        // A poor or stale fix can be tens of metres out: it would skip a turn or
        // trigger a false reroute. Keep the last good guidance until GPS recovers.
        guard location.horizontalAccuracy <= maxFixAccuracyMetres,
              -location.timestamp.timeIntervalSinceNow <= maxFixAge else { return }
        guard let fix = track.project(location.coordinate, hint: lastSegment) else { return }

        // Off-route detection; the fix is known to be good to within maxFixAccuracyMetres.
        let onRoute = fix.offset <= offRouteMetres
        if onRoute {
            offRouteCount = 0
            // Only an on-route fix moves the search hint, so a stray fix can't snap
            // the rider onto another part of the route (a parallel road, the way back).
            lastSegment = fix.segment
        } else {
            offRouteCount += 1
            if offRouteCount >= 3, Date().timeIntervalSince(lastReroute) > 12 {
                AppLog.log("Nav", "Off route by \(Int(fix.offset)) m - rerouting")
                calculateRoute(isReroute: true)
                return
            }
        }

        let rem = max(track.total - fix.along, 0)
        remaining = rem
        let fraction = track.total > 0 ? rem / track.total : 0
        eta = Date().addingTimeInterval(track.expectedTravelTime * fraction)

        // Arrival: along-route distance, or close to the pin itself (Apple's route
        // can end short of or beside the destination coordinate).
        let toPin = destination.map {
            location.distance(from: CLLocation(latitude: $0.placemark.coordinate.latitude,
                                               longitude: $0.placemark.coordinate.longitude))
        } ?? .infinity
        if rem < arriveMetres || (toPin < arriveMetres + 10 && rem < 150) {
            didArrive()
            return
        }

        let maneuvers = track.maneuvers
        guard !maneuvers.isEmpty else { return }
        targetIndex = min(targetIndex, maneuvers.count - 1)
        if onRoute {
            while targetIndex < maneuvers.count - 1,
                  fix.along > maneuvers[targetIndex].along + advancePastMetres {
                targetIndex += 1
            }
        }
        let next = maneuvers[targetIndex]

        // Inside the turn (up to advancePastMetres past it) the distance reads 0.
        var toTurn = max(next.along - fix.along, 0)
        if targetIndex != smoothedTarget {
            smoothedTarget = targetIndex
            minTurnDistance = toTurn
        } else if toTurn < minTurnDistance || toTurn > minTurnDistance + jitterToleranceMetres {
            minTurnDistance = toTurn
        } else {
            toTurn = minTurnDistance // GPS drift backwards: keep the lower reading
        }

        nextInstruction = next.instruction
        nextIcon = next.icon
        distanceToNext = toTurn

        bike?.show(DashGuidance(
            icon: next.icon,
            distance: DashFormatter.distance(toTurn),
            road: next.road,
            eta: eta.map(DashFormatter.eta) ?? "",
            remaining: DashFormatter.remaining(rem)
        ))
        liveActivity.update(liveState(symbol: TurnGlyph.symbol(for: next.icon),
                                      distance: DashFormatter.distance(toTurn),
                                      instruction: next.instruction))
    }

    /// Live Activity content; ETA and remaining come from the current tracking state.
    private func liveState(symbol: String, distance: String, instruction: String,
                           arrived: Bool = false, rerouting: Bool = false) -> LiveActivityController.State {
        LiveActivityController.State(
            symbol: symbol,
            distance: distance,
            instruction: instruction,
            eta: arrived ? "" : (eta.map(DashFormatter.eta) ?? ""),
            remaining: arrived ? "" : DashFormatter.remaining(remaining),
            arrived: arrived,
            rerouting: rerouting
        )
    }

    private func didArrive() {
        arrived = true
        nextInstruction = "You have arrived"
        nextIcon = BccuProtocol.TurnIcon.end.rawValue
        distanceToNext = 0
        AppLog.log("Nav", "Arrived")
        bike?.show(DashGuidance(icon: BccuProtocol.TurnIcon.end.rawValue, distance: "0 m",
                                road: "You have arrived", eta: "", remaining: ""))
        bike?.showBanner("Arrived", icon: .targetReached, seconds: 6)
        liveActivity.end(final: liveState(symbol: "flag.checkered", distance: "",
                                          instruction: "You have arrived", arrived: true),
                         linger: 60)
        let work = DispatchWorkItem { [weak self] in self?.stop() }
        arrivalWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 10, execute: work)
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
        guard let loc = locations.last, loc.horizontalAccuracy >= 0 else { return }
        position = loc
        if destination != nil, track == nil, routeOptions.isEmpty, !isCalculating, !arrived,
           Date().timeIntervalSince(lastReroute) > 10 {
            errorMessage = nil
            calculateRoute(isReroute: false)
        }
        update(with: loc)
    }

    func locationManager(_ manager: CLLocationManager, didUpdateHeading newHeading: CLHeading) {
        let h = newHeading.trueHeading >= 0 ? newHeading.trueHeading : newHeading.magneticHeading
        if h >= 0 { compassHeading = h }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        AppLog.log("Nav", "Location error: \(error.localizedDescription)")
    }
}
