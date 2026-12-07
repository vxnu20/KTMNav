import Foundation
import CoreLocation
import MapKit

/// A whole trip: one Apple Maps route per leg (rider -> stop 1 -> ... -> destination).
/// Apple Maps routes only from A to B, so a trip with stops is routed leg by leg
/// and joined here. Without stops it is a single leg.
struct TripRoute {
    let legs: [MKRoute]

    var distance: CLLocationDistance { legs.reduce(0) { $0 + $1.distance } }
    var expectedTravelTime: TimeInterval { legs.reduce(0) { $0 + $1.expectedTravelTime } }
    /// Road summary of the first leg, e.g. "NH 48".
    var name: String { legs.first?.name ?? "" }
    var hasTolls: Bool { legs.contains { $0.hasTolls } }
    var hasHighways: Bool { legs.contains { $0.hasHighways } }

    var polylines: [MKPolyline] { legs.map(\.polyline) }
    var coordinates: [CLLocationCoordinate2D] { legs.flatMap { $0.polyline.coordinates } }
    var boundingMapRect: MKMapRect {
        legs.map(\.polyline.boundingMapRect).reduce(MKMapRect.null) { $0.union($1) }
    }
    /// Where to put the duration label: halfway along the first leg, which is the
    /// part that differs between the alternatives.
    var labelCoordinate: CLLocationCoordinate2D {
        legs.first?.polyline.midpoint ?? kCLLocationCoordinate2DInvalid
    }
}
