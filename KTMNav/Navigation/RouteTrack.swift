import Foundation
import CoreLocation
import MapKit

/// A route flattened into one polyline with cumulative distances, plus the
/// maneuver points along it. Used to work out "distance to next turn" from a
/// GPS fix by projecting the fix onto the route.
struct RouteTrack {

    struct Maneuver {
        let along: Double          // metres from route start
        let instruction: String
        let road: String
        let icon: UInt8
        /// Set when this is the arrival at an intermediate stop: index into the trip's stops.
        var stopIndex: Int? = nil
    }

    let coords: [CLLocationCoordinate2D]
    let cumulative: [Double]
    let maneuvers: [Maneuver]
    let expectedTravelTime: TimeInterval
    /// Distance along the route of each pending waypoint (keyed by its index in the trip).
    let waypointAlong: [Int: Double]

    var total: Double { cumulative.last ?? 0 }

    /// `legs` run from the rider to the destination. `waypoints` describes the end of
    /// every leg except the last: the trip's stops and via points, with their index in
    /// the trip.
    init(legs: [MKRoute], waypoints: [(index: Int, name: String, isVia: Bool)], leftHandTraffic: Bool) {
        // Apple's step semantics: a step's polyline is the stretch you ride BEFORE its
        // instruction, and the instruction ("Turn right onto X", "Arrive at the
        // destination") happens at the END of that polyline. Verified against MKDirections:
        // the turn angle at a step's end matches its instruction; at its start it matches
        // the previous step's. So each maneuver is placed at its step's end point.
        struct StepEnd {
            let index: Int       // coordinate index where the step ends (the maneuver point)
            let step: MKRoute.Step
            let leg: Int
            let firstInLeg: Bool
            let lastInLeg: Bool
        }
        var coords: [CLLocationCoordinate2D] = []
        var stepEnds: [StepEnd] = []
        var legEnd: [Int] = []   // coordinate index where each leg ends

        for (l, leg) in legs.enumerated() {
            let steps = leg.steps
            for (n, step) in steps.enumerated() {
                let pts = step.polyline.coordinates
                guard !pts.isEmpty else { continue }
                if let last = coords.last, let first = pts.first, Self.metres(last, first) < 0.5 {
                    coords.append(contentsOf: pts.dropFirst())
                } else {
                    coords.append(contentsOf: pts)
                }
                stepEnds.append(StepEnd(index: coords.count - 1, step: step, leg: l,
                                        firstInLeg: n == 0, lastInLeg: n == steps.count - 1))
            }
            legEnd.append(max(coords.count - 1, 0))
        }
        if coords.isEmpty {
            coords = legs.flatMap { $0.polyline.coordinates }
            legEnd = legs.isEmpty ? [] : [max(coords.count - 1, 0)]
        }

        var cum = [0.0]
        for i in 1..<max(coords.count, 1) { cum.append(cum[i - 1] + Self.metres(coords[i - 1], coords[i])) }
        let total = cum.last ?? 0
        let lastLeg = legs.count - 1

        var maneuvers: [Maneuver] = []
        for entry in stepEnds {
            let text = entry.step.instructions.trimmingCharacters(in: .whitespaces)
            // A leg's first step is the departure ("" or "Proceed to ..."): not a maneuver to show.
            if entry.firstInLeg || text.isEmpty { continue }
            let along = cum[min(entry.index, cum.count - 1)]
            // Apple's "arrive" step of an intermediate leg: replaced by the stop maneuver below.
            if entry.lastInLeg && entry.leg < lastLeg { continue }
            let isFinal = entry.lastInLeg && entry.leg == lastLeg
            let angle = Self.turnAngle(coords: coords, cumulative: cum, at: entry.index)
            maneuvers.append(Maneuver(
                along: along,
                instruction: text,
                road: isFinal ? "Destination" : DashFormatter.road(from: text),
                icon: ManeuverMapper.icon(instruction: text, turnAngle: angle, isFinal: isFinal, leftHandTraffic: leftHandTraffic)
            ))
        }
        // The end of every intermediate leg: arriving at a stop, or passing a via point.
        var waypointAlong: [Int: Double] = [:]
        for (l, wp) in zip(0..<max(lastLeg, 0), waypoints) where l < legEnd.count {
            let along = cum[min(legEnd[l], cum.count - 1)]
            waypointAlong[wp.index] = along
            if !wp.isVia {
                maneuvers.append(Maneuver(along: along,
                                          instruction: "Arrive at \(wp.name)",
                                          road: wp.name,
                                          icon: BccuProtocol.TurnIcon.end.rawValue,
                                          stopIndex: wp.index))
            } else if let angle = Self.turnAngle(coords: coords, cumulative: cum, at: legEnd[l]), abs(angle) >= 30 {
                // Apple routes each leg on its own and doesn't know which way the rider
                // arrives, so a turn (or U-turn) at a via point has no instruction of its
                // own. Announce it from the geometry.
                let (text, icon) = Self.joinManeuver(angle: angle, leftHandTraffic: leftHandTraffic)
                maneuvers.append(Maneuver(along: along, instruction: text, road: text, icon: icon))
            }
        }
        maneuvers.sort { $0.along < $1.along }
        if maneuvers.last.map({ total - $0.along > 30 || $0.stopIndex != nil }) ?? true {
            maneuvers.append(Maneuver(along: total, instruction: "Arrive at destination",
                                      road: "Destination", icon: BccuProtocol.TurnIcon.end.rawValue))
        }

        self.coords = coords
        self.cumulative = cum
        self.maneuvers = maneuvers
        self.expectedTravelTime = legs.reduce(0) { $0 + $1.expectedTravelTime }
        self.waypointAlong = waypointAlong
    }

    /// Instruction and dash icon for a turn measured from the route geometry.
    static func joinManeuver(angle: Double, leftHandTraffic: Bool) -> (String, UInt8) {
        typealias Icon = BccuProtocol.TurnIcon
        let side = angle > 0 ? "right" : "left"
        switch abs(angle) {
        case ..<45: return ("Bear \(side)", (angle > 0 ? Icon.lightRight : Icon.lightLeft).rawValue)
        case ..<135: return ("Turn \(side)", (angle > 0 ? Icon.quiteRight : Icon.quiteLeft).rawValue)
        case ..<165: return ("Sharp \(side)", (angle > 0 ? Icon.heavyRight : Icon.heavyLeft).rawValue)
        default: return ("Make a U-turn", (leftHandTraffic ? Icon.uturnRight : Icon.uturnLeft).rawValue)
        }
    }

    // MARK: Projection

    struct Fix {
        let along: Double      // metres along the route
        let offset: Double     // metres from the route line
        let segment: Int
    }

    /// Project a location onto the route. `hint` = last matched segment to search near.
    func project(_ c: CLLocationCoordinate2D, hint: Int?) -> Fix? {
        guard coords.count >= 2 else { return nil }
        if let hint {
            let lo = max(0, hint - 10), hi = min(coords.count - 2, hint + 400)
            if let f = bestFix(c, range: lo...hi), f.offset < 60 { return f }
        }
        return bestFix(c, range: 0...(coords.count - 2))
    }

    private func bestFix(_ c: CLLocationCoordinate2D, range: ClosedRange<Int>) -> Fix? {
        var best: Fix?
        let kx = 111_320.0 * cos(c.latitude * .pi / 180), ky = 110_540.0
        for i in range {
            let a = coords[i], b = coords[i + 1]
            let ax = (a.longitude - c.longitude) * kx, ay = (a.latitude - c.latitude) * ky
            let bx = (b.longitude - c.longitude) * kx, by = (b.latitude - c.latitude) * ky
            let dx = bx - ax, dy = by - ay
            let len2 = dx * dx + dy * dy
            var t = len2 > 0 ? -(ax * dx + ay * dy) / len2 : 0
            t = min(max(t, 0), 1)
            let px = ax + t * dx, py = ay + t * dy
            let d = (px * px + py * py).squareRoot()
            if best == nil || d < best!.offset {
                let segLen = cumulative[i + 1] - cumulative[i]
                best = Fix(along: cumulative[i] + t * segLen, offset: d, segment: i)
            }
        }
        return best
    }

    // MARK: Geometry helpers

    static func metres(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }

    static func bearing(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double {
        let la1 = a.latitude * .pi / 180, la2 = b.latitude * .pi / 180
        let dLon = (b.longitude - a.longitude) * .pi / 180
        let y = sin(dLon) * cos(la2)
        let x = cos(la1) * sin(la2) - sin(la1) * cos(la2) * cos(dLon)
        return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Signed angle (positive = right turn) between travel ~25 m before and ~25 m after point `i`.
    static func turnAngle(coords: [CLLocationCoordinate2D], cumulative: [Double], at i: Int) -> Double? {
        guard i > 0, i < coords.count - 1 else { return nil }
        var before = i - 1
        while before > 0 && cumulative[i] - cumulative[before] < 25 { before -= 1 }
        var after = i + 1
        while after < coords.count - 1 && cumulative[after] - cumulative[i] < 25 { after += 1 }
        let inB = bearing(coords[before], coords[i])
        let outB = bearing(coords[i], coords[after])
        var d = outB - inB
        if d > 180 { d -= 360 }
        if d < -180 { d += 360 }
        return d
    }
}

extension MKPolyline {
    var coordinates: [CLLocationCoordinate2D] {
        var out = [CLLocationCoordinate2D](repeating: kCLLocationCoordinate2DInvalid, count: pointCount)
        getCoordinates(&out, range: NSRange(location: 0, length: pointCount))
        return out
    }
}
