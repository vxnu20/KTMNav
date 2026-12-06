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
    }

    let coords: [CLLocationCoordinate2D]
    let cumulative: [Double]
    let maneuvers: [Maneuver]
    let expectedTravelTime: TimeInterval

    var total: Double { cumulative.last ?? 0 }

    init(route: MKRoute, leftHandTraffic: Bool) {
        var coords: [CLLocationCoordinate2D] = []
        var stepStarts: [(index: Int, step: MKRoute.Step)] = []

        for step in route.steps {
            let pts = step.polyline.coordinates
            guard !pts.isEmpty else { continue }
            var startIndex = coords.count
            if let last = coords.last, let first = pts.first, Self.metres(last, first) < 0.5 {
                startIndex = coords.count - 1
                coords.append(contentsOf: pts.dropFirst())
            } else {
                coords.append(contentsOf: pts)
            }
            stepStarts.append((startIndex, step))
        }
        if coords.isEmpty { coords = route.polyline.coordinates }

        var cum = [0.0]
        for i in 1..<max(coords.count, 1) { cum.append(cum[i - 1] + Self.metres(coords[i - 1], coords[i])) }
        let total = cum.last ?? 0

        var maneuvers: [Maneuver] = []
        for (n, entry) in stepStarts.enumerated() {
            let text = entry.step.instructions.trimmingCharacters(in: .whitespaces)
            // Step 0 is the departure ("" or "Proceed to ..."): not a maneuver to show.
            if n == 0 { continue }
            if text.isEmpty { continue }
            let along = cum[min(entry.index, cum.count - 1)]
            let isFinal = n == stepStarts.count - 1 && total - along < 30
            let angle = Self.turnAngle(coords: coords, cumulative: cum, at: entry.index)
            maneuvers.append(Maneuver(
                along: along,
                instruction: text,
                road: isFinal ? "Destination" : DashFormatter.road(from: text),
                icon: ManeuverMapper.icon(instruction: text, turnAngle: angle, isFinal: isFinal, leftHandTraffic: leftHandTraffic)
            ))
        }
        if maneuvers.last.map({ total - $0.along > 30 }) ?? true {
            maneuvers.append(Maneuver(along: total, instruction: "Arrive at destination",
                                      road: "Destination", icon: BccuProtocol.TurnIcon.end.rawValue))
        }

        self.coords = coords
        self.cumulative = cum
        self.maneuvers = maneuvers
        self.expectedTravelTime = route.expectedTravelTime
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

    /// Point (and travel bearing) at a distance along the route - used by the simulator.
    func point(atAlong s: Double) -> (CLLocationCoordinate2D, Double) {
        let s = min(max(s, 0), total)
        var i = 0
        while i < cumulative.count - 2 && cumulative[i + 1] < s { i += 1 }
        let a = coords[i], b = coords[min(i + 1, coords.count - 1)]
        let seg = cumulative[min(i + 1, cumulative.count - 1)] - cumulative[i]
        let t = seg > 0 ? (s - cumulative[i]) / seg : 0
        let c = CLLocationCoordinate2D(latitude: a.latitude + (b.latitude - a.latitude) * t,
                                       longitude: a.longitude + (b.longitude - a.longitude) * t)
        return (c, Self.bearing(a, b))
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
