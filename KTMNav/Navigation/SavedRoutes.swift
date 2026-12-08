import Foundation
import CoreLocation
import MapKit

/// A route the rider chose and saved for later. The path is kept so that, when
/// it's opened again, the closest fresh Apple Maps alternative can be preselected.
struct SavedRoute: Codable, Identifiable, Equatable {
    var id = UUID()
    var name: String
    var destinationName: String
    var destinationLatitude: Double
    var destinationLongitude: Double
    /// Road summary from MapKit, e.g. "NH 48".
    var via: String
    var distance: Double
    var expectedTravelTime: TimeInterval
    /// Route path as [latitude, longitude] pairs, thinned to roughly every 30 m.
    var path: [[Double]]
    var savedAt: Date
    /// Stops and via points between start and destination, in order. Optional so
    /// routes saved before stops existed still load.
    var stops: [SavedStop]?

    struct SavedStop: Codable, Equatable {
        var name: String
        var latitude: Double
        var longitude: Double
        /// True for a via point. Optional: routes saved before via points are all stops.
        var isVia: Bool?

        var mapItem: MKMapItem {
            let item = MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)))
            item.name = name
            return item
        }
    }

    var waypoints: [Waypoint] {
        (stops ?? []).map { Waypoint(item: $0.mapItem, isVia: $0.isVia ?? false) }
    }
    var stopCount: Int { (stops ?? []).filter { !($0.isVia ?? false) }.count }
    var viaCount: Int { (stops ?? []).filter { $0.isVia ?? false }.count }

    var destination: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: destinationLatitude, longitude: destinationLongitude)
    }

    var pathCoordinates: [CLLocationCoordinate2D] {
        path.compactMap { $0.count == 2 ? CLLocationCoordinate2D(latitude: $0[0], longitude: $0[1]) : nil }
    }

    var mapItem: MKMapItem {
        let item = MKMapItem(placemark: MKPlacemark(coordinate: destination))
        item.name = destinationName
        return item
    }

    init(name: String, destinationName: String, route: TripRoute, waypoints: [Waypoint]) {
        let dest = route.coordinates.last ?? route.legs.last?.polyline.coordinate ?? kCLLocationCoordinate2DInvalid
        self.name = name
        self.destinationName = destinationName
        self.destinationLatitude = dest.latitude
        self.destinationLongitude = dest.longitude
        self.via = route.name
        self.distance = route.distance
        self.expectedTravelTime = route.expectedTravelTime
        self.path = RouteMatcher.thin(route.coordinates).map { [$0.latitude, $0.longitude] }
        self.savedAt = Date()
        self.stops = waypoints.isEmpty ? nil : waypoints.map { wp in
            SavedStop(name: wp.name,
                      latitude: wp.coordinate.latitude,
                      longitude: wp.coordinate.longitude,
                      isVia: wp.isVia ? true : nil)
        }
    }
}

/// Saved routes, persisted as JSON in Application Support. Newest first.
final class SavedRoutesStore: ObservableObject {
    @Published private(set) var routes: [SavedRoute] = []

    var lastSaved: SavedRoute? { routes.first }

    private let fileURL: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("saved-routes.json")
    }()

    init() { load() }

    func add(_ route: SavedRoute) {
        routes.insert(route, at: 0)
        persist()
    }

    func rename(_ id: UUID, to name: String) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let i = routes.firstIndex(where: { $0.id == id }) else { return }
        routes[i].name = trimmed
        persist()
    }

    func delete(_ id: UUID) {
        routes.removeAll { $0.id == id }
        persist()
    }

    func delete(at offsets: IndexSet) {
        for i in offsets.sorted(by: >) where routes.indices.contains(i) { routes.remove(at: i) }
        persist()
    }

    /// True when this exact route option to this destination is already saved.
    func contains(route: TripRoute, destinationName: String, waypointCount: Int) -> Bool {
        routes.contains {
            $0.destinationName == destinationName && $0.via == route.name
                && ($0.stops?.count ?? 0) == waypointCount
                && abs($0.distance - route.distance) < 200
        }
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL) else { return }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        routes = ((try? decoder.decode([SavedRoute].self, from: data)) ?? [])
            .sorted { $0.savedAt > $1.savedAt }
    }

    private func persist() {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        do {
            try encoder.encode(routes).write(to: fileURL, options: [.atomic, .completeFileProtection])
        } catch {
            AppLog.log("Routes", "!! Could not save routes: \(error.localizedDescription)")
        }
    }
}

/// Compares route geometry, so a saved route can be matched to fresh alternatives.
enum RouteMatcher {

    /// Keep a point roughly every `spacing` metres (always keeps first and last).
    static func thin(_ coords: [CLLocationCoordinate2D], spacing: Double = 30, maxPoints: Int = 2000) -> [CLLocationCoordinate2D] {
        guard var last = coords.first else { return [] }
        var out = [last]
        for c in coords.dropFirst() where RouteTrack.metres(last, c) >= spacing {
            out.append(c)
            last = c
        }
        if let end = coords.last, let l = out.last, l.latitude != end.latitude || l.longitude != end.longitude {
            out.append(end)
        }
        if out.count > maxPoints {
            let step = Double(out.count) / Double(maxPoints)
            out = (0..<maxPoints).map { out[Int(Double($0) * step)] }
        }
        return out
    }

    /// Fraction (0...1) of the saved path that lies within `tolerance` metres of `candidate`.
    static func overlap(saved: [CLLocationCoordinate2D], candidate: [CLLocationCoordinate2D], tolerance: Double = 60) -> Double {
        let cand = thin(candidate, spacing: 25)
        guard !saved.isEmpty, !cand.isEmpty else { return 0 }
        var hits = 0
        for p in saved {
            let kx = 111_320.0 * cos(p.latitude * .pi / 180), ky = 110_540.0
            let near = cand.contains { c in
                let dx = (c.longitude - p.longitude) * kx, dy = (c.latitude - p.latitude) * ky
                return dx * dx + dy * dy <= tolerance * tolerance
            }
            if near { hits += 1 }
        }
        return Double(hits) / Double(saved.count)
    }

    /// Index of the candidate route that best follows the saved path.
    static func bestMatch(for saved: [CLLocationCoordinate2D], in routes: [TripRoute]) -> Int {
        guard routes.count > 1, !saved.isEmpty else { return 0 }
        let scores = routes.map { overlap(saved: saved, candidate: $0.coordinates) }
        return scores.indices.max { scores[$0] < scores[$1] } ?? 0
    }
}
