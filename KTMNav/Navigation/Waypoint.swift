import Foundation
import CoreLocation
import MapKit

/// A point the trip passes through between the start and the destination.
/// A stop is announced on the dash ("Stop 1 reached") and holds guidance while
/// parked; a via point only shapes the route and is passed silently.
struct Waypoint: Identifiable {
    let id = UUID()
    var item: MKMapItem
    var isVia: Bool

    var coordinate: CLLocationCoordinate2D { item.placemark.coordinate }
    var name: String { item.name ?? (isVia ? "Via point" : "Stop") }

    static func stop(_ item: MKMapItem) -> Waypoint {
        Waypoint(item: item, isVia: false)
    }

    static func via(at coordinate: CLLocationCoordinate2D) -> Waypoint {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: coordinate))
        item.name = "Via point"
        return Waypoint(item: item, isVia: true)
    }
}
