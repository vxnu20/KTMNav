import Foundation
import CoreLocation
import MapKit

/// Turn-by-turn engine on Apple Maps routing (MapKit, no API key): computes a
/// route (leg by leg when there are stops), tracks the rider along it from GPS,
/// reroutes when off course, and feeds the dash through `BikeConnection.show(_:)`.
final class NavigationEngine: NSObject, ObservableObject {

    // MARK: Published UI state

    @Published private(set) var authorization: CLAuthorizationStatus = .notDetermined
    @Published private(set) var position: CLLocation?
    /// Compass heading (true north, else magnetic), only updated while navigating.
    /// The map uses it only when GPS has no course (stopped or very slow).
    @Published private(set) var compassHeading: Double?
    @Published private(set) var route: TripRoute?
    @Published private(set) var destination: MKMapItem?
    /// Stops and via points between here and the destination, in order.
    @Published private(set) var waypoints: [Waypoint] = []
    /// Index into `waypoints` of the first one not reached or passed yet.
    @Published private(set) var nextWaypointIndex = 0
    /// Distance along the route to the next stop, while navigating.
    @Published private(set) var distanceToNextStop: Double?
    /// Index of the next stop (not via point) still ahead.
    var nextStopIndex: Int? {
        guard nextWaypointIndex < waypoints.count else { return nil }
        return (nextWaypointIndex..<waypoints.count).first { !waypoints[$0].isVia }
    }
    var nextStop: Waypoint? { nextStopIndex.map { waypoints[$0] } }
    var stopCount: Int { waypoints.filter { !$0.isVia }.count }
    var viaCount: Int { waypoints.filter(\.isVia).count }
    /// 1-based number of the stop at `index`, counting stops only (not via points).
    func stopNumber(_ index: Int) -> Int {
        waypoints.prefix(index + 1).filter { !$0.isVia }.count
    }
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
    @Published private(set) var routeOptions: [TripRoute] = []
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
    /// Identifies the latest routing request; older results are dropped.
    private var routingToken = UUID()
    /// The stop just reached and where: the dash stays on "Stop N reached" until the
    /// rider rides away, so someone parked at the stop doesn't see the next leg yet.
    private var heldStop: (index: Int, at: CLLocation)?
    /// Leave the "reached" hold once this far from where the stop was reached at
    /// riding speed (or `holdReleaseAnyMetres` at any speed); GPS drift while parked
    /// stays well below this.
    private let holdReleaseMetres: Double = 40
    private let holdReleaseSpeed: Double = 2 // m/s, ~7 km/h
    private let holdReleaseAnyMetres: Double = 100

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
        waypoints = saved.waypoints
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
        waypoints = []
        nextWaypointIndex = 0
        distanceToNextStop = nil
        routingToken = UUID() // drop any routing still in flight
        heldStop = nil
        arrived = false
        lastSegment = nil
        resetTarget()
        nextInstruction = ""
        setBackgroundLocation(false)
        liveActivity.end()
        if wasGuiding { bike?.show(nil) }
    }

    // MARK: Stops and via points

    /// Add a stop before the destination (while choosing a route) and re-plan.
    func addStop(_ item: MKMapItem) {
        waypoints.append(.stop(item))
        replan()
    }

    /// Long-press on the map while choosing a route: route through this point.
    /// It goes between the two trip points where it adds the least detour.
    func addViaPoint(at coordinate: CLLocationCoordinate2D) {
        guard !isNavigating, let destination else { return }
        let start = position?.coordinate ?? routeOptions.first?.coordinates.first ?? coordinate
        let points = [start] + waypoints.map(\.coordinate) + [destination.placemark.coordinate]
        var best = waypoints.count, bestCost = Double.infinity
        for k in 0..<(points.count - 1) {
            let cost = RouteTrack.metres(points[k], coordinate) + RouteTrack.metres(coordinate, points[k + 1])
                - RouteTrack.metres(points[k], points[k + 1])
            if cost < bestCost { bestCost = cost; best = k }
        }
        waypoints.insert(.via(at: coordinate), at: best)
        AppLog.log("Nav", "Via point added as point \(best + 1) of \(waypoints.count)")
        replan()
    }

    func removeWaypoint(_ id: Waypoint.ID) {
        guard !isNavigating, let i = waypoints.firstIndex(where: { $0.id == id }) else { return }
        waypoints.remove(at: i)
        replan()
    }

    func removeWaypoints(at offsets: IndexSet) {
        for i in offsets.sorted(by: >) where waypoints.indices.contains(i) { waypoints.remove(at: i) }
        replan()
    }

    func moveWaypoints(from offsets: IndexSet, to destinationIndex: Int) {
        let moving = offsets.sorted().filter { waypoints.indices.contains($0) }.map { waypoints[$0] }
        var rest = waypoints.enumerated().filter { !offsets.contains($0.offset) }.map(\.element)
        let insertAt = min(destinationIndex - offsets.filter { $0 < destinationIndex }.count, rest.count)
        rest.insert(contentsOf: moving, at: max(insertAt, 0))
        waypoints = rest
        replan()
    }

    /// Give up on the next stop mid-ride and route on to the one after (or the
    /// destination). Via points before that stop are dropped with it.
    func skipNextStop() {
        guard isNavigating, let i = nextStopIndex else { return }
        AppLog.log("Nav", "Skipping stop \(stopNumber(i)) \"\(waypoints[i].name)\"")
        nextWaypointIndex = i + 1
        distanceToNextStop = nil
        calculateRoute(isReroute: true)
    }

    private func replan() {
        guard destination != nil, !isNavigating else { return }
        routeOptions = []
        selectedOption = 0
        preferredPath = nil
        calculateRoute(isReroute: false)
    }

    private func reachedStop(_ index: Int, at location: CLLocation) {
        guard index >= nextWaypointIndex, waypoints.indices.contains(index), !waypoints[index].isVia else { return }
        nextWaypointIndex = index + 1
        distanceToNextStop = nil
        heldStop = (index, location)
        let n = stopNumber(index)
        AppLog.log("Nav", "Reached stop \(n) \"\(waypoints[index].name)\" - holding until the rider moves on")
        bike?.showBanner("Stop \(n) reached", icon: .waypoint, seconds: 5)
    }

    /// Dash, phone and Live Activity while held at a reached stop.
    private func showStopReached(_ index: Int) {
        let text = "Stop \(stopNumber(index)) reached"
        let name = waypoints.indices.contains(index) ? waypoints[index].name : ""
        nextInstruction = name.isEmpty ? text : "\(text) · \(name)"
        nextIcon = BccuProtocol.TurnIcon.end.rawValue
        distanceToNext = 0
        bike?.show(DashGuidance(icon: BccuProtocol.TurnIcon.end.rawValue, distance: "", road: text,
                                eta: eta.map(DashFormatter.eta) ?? "",
                                remaining: DashFormatter.remaining(remaining)))
        liveActivity.update(liveState(symbol: "flag.checkered", distance: "", instruction: nextInstruction))
    }

    // MARK: Route calculation

    private func calculateRoute(isReroute: Bool) {
        guard let destination else { return }
        guard let from = position else {
            errorMessage = "Waiting for your GPS position…"
            return
        }
        isCalculating = true
        lastReroute = Date()
        let token = UUID()
        routingToken = token
        let firstPending = min(nextWaypointIndex, waypoints.count)
        let pending = Array(waypoints[firstPending...])
        let points = [MKMapItem(placemark: MKPlacemark(coordinate: from.coordinate))] + pending.map(\.item) + [destination]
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

        Task { @MainActor [weak self] in
            // Offer choices up front (first leg only); a reroute mid-ride takes the best.
            let legs = await Self.routeLegs(points: points, alternatesForFirstLeg: !isReroute)
            guard let self, self.routingToken == token else { return }
            self.isCalculating = false

            if let failed = legs.firstIndex(where: { $0.isEmpty }) {
                let failedIndex = firstPending + failed
                let isWaypoint = failed < pending.count
                let isVia = isWaypoint && pending[failed].isVia
                let name = isWaypoint ? (isVia ? "the via point" : pending[failed].name) : (points[failed + 1].name ?? "the destination")
                AppLog.log("Nav", "!! Routing failed: no route to \(name)")
                if isReroute { return } // keep the old route; off-route detection retries
                if isWaypoint, self.waypoints.indices.contains(failedIndex) {
                    // Drop the unreachable point and plan the rest of the trip.
                    self.waypoints.remove(at: failedIndex)
                    self.errorMessage = isVia
                        ? "No road route through that point. The via point was removed."
                        : "No route found to \(name). The stop was removed."
                    self.calculateRoute(isReroute: false)
                } else {
                    self.errorMessage = "No route found to \(name)"
                    self.destination = nil // don't keep retrying; the rider can search again
                    self.waypoints = []
                }
                return
            }

            let laterLegs = legs.dropFirst().map { $0[0] }
            let options = legs[0].map { TripRoute(legs: [$0] + laterLegs) }
            if isReroute {
                self.apply(options[0])
            } else {
                AppLog.log("Nav", "\(options.count) route option(s), \(legs.count) leg(s)")
                if let path = self.preferredPath {
                    self.selectedOption = RouteMatcher.bestMatch(for: path, in: options)
                    AppLog.log("Nav", "Saved route matched to option \(self.selectedOption + 1)")
                } else {
                    self.selectedOption = 0
                }
                self.routeOptions = options
            }
        }
    }

    /// Route every leg (point i -> point i+1) at the same time. An empty entry means
    /// that leg has no route.
    private static func routeLegs(points: [MKMapItem], alternatesForFirstLeg: Bool) async -> [[MKRoute]] {
        let requests: [MKDirections.Request] = (0..<(points.count - 1)).map { i in
            let req = MKDirections.Request()
            req.source = points[i]
            req.destination = points[i + 1]
            req.transportType = .automobile
            req.requestsAlternateRoutes = alternatesForFirstLeg && i == 0
            return req
        }
        return await withTaskGroup(of: (Int, [MKRoute]).self) { group in
            for (i, req) in requests.enumerated() {
                group.addTask {
                    let routes = (try? await MKDirections(request: req).calculate().routes) ?? []
                    return (i, routes)
                }
            }
            var out = [[MKRoute]](repeating: [], count: requests.count)
            for await (i, routes) in group { out[i] = routes }
            return out
        }
    }

    private func apply(_ r: TripRoute) {
        let lht = bike?.leftHandTraffic ?? false
        route = r
        let pending = (min(nextWaypointIndex, waypoints.count)..<waypoints.count).map {
            (index: $0, name: waypoints[$0].name, isVia: waypoints[$0].isVia)
        }
        track = RouteTrack(legs: r.legs, waypoints: pending, leftHandTraffic: lht)
        heldStop = nil
        lastSegment = nil
        resetTarget()
        offRouteCount = 0
        isNavigating = true
        setBackgroundLocation(true)
        AppLog.log("Nav", "Route \"\(r.name)\": \(Int(r.distance)) m, \(r.legs.count) leg(s), \(track?.maneuvers.count ?? 0) maneuvers")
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
            // Parked at a stop (the car park can be well off the road): don't reroute.
            if heldStop == nil, offRouteCount >= 3, Date().timeIntervalSince(lastReroute) > 12 {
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

        // Riding away from a reached stop ends the hold.
        if let held = heldStop {
            let moved = location.distance(from: held.at)
            if (moved >= holdReleaseMetres && location.speed > holdReleaseSpeed) || moved >= holdReleaseAnyMetres {
                heldStop = nil
                AppLog.log("Nav", "Moving on from stop \(held.index + 1) (\(Int(moved)) m) - resuming guidance")
            }
        }

        let maneuvers = track.maneuvers
        guard !maneuvers.isEmpty else { return }
        targetIndex = min(targetIndex, maneuvers.count - 1)
        if onRoute {
            while targetIndex < maneuvers.count - 1,
                  fix.along > maneuvers[targetIndex].along + advancePastMetres {
                if let s = maneuvers[targetIndex].stopIndex { reachedStop(s, at: location) }
                targetIndex += 1
            }
            // Via points are passed silently once the rider is beyond them.
            while nextWaypointIndex < waypoints.count, waypoints[nextWaypointIndex].isVia,
                  let a = track.waypointAlong[nextWaypointIndex], fix.along > a + advancePastMetres {
                AppLog.log("Nav", "Passed via point \(nextWaypointIndex + 1)")
                nextWaypointIndex += 1
            }
        }
        // At a stop's pin (Apple's leg can end beside it): count it as reached.
        if let s = maneuvers[targetIndex].stopIndex, targetIndex < maneuvers.count - 1,
           waypoints.indices.contains(s) {
            let pin = waypoints[s].coordinate
            if location.distance(from: CLLocation(latitude: pin.latitude, longitude: pin.longitude)) < arriveMetres + 10 {
                reachedStop(s, at: location)
                targetIndex += 1
            }
        }
        let next = maneuvers[targetIndex]
        distanceToNextStop = nextStopIndex.flatMap { track.waypointAlong[$0] }.map { max($0 - fix.along, 0) }

        if let held = heldStop {
            showStopReached(held.index)
            return
        }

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
