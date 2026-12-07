import SwiftUI
import MapKit

/// Destination search using Apple's local search autocomplete.
struct SearchView: View {
    var title = "Where to?"
    let onPick: (MKMapItem) -> Void

    @EnvironmentObject var nav: NavigationEngine
    @StateObject private var model = SearchModel()
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(model.results, id: \.self) { completion in
                Button {
                    Task {
                        if let item = await model.resolve(completion) { onPick(item) }
                    }
                } label: {
                    VStack(alignment: .leading) {
                        Text(completion.title).foregroundStyle(.primary)
                        if !completion.subtitle.isEmpty {
                            Text(completion.subtitle).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .overlay {
                if model.query.isEmpty {
                    ContentUnavailableView("Search a destination", systemImage: "magnifyingglass",
                                           description: Text("Address, place or business"))
                }
            }
            .searchable(text: $model.query, placement: .navigationBarDrawer(displayMode: .always))
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .onAppear {
                if let p = nav.position {
                    model.completer.region = MKCoordinateRegion(center: p.coordinate,
                                                                latitudinalMeters: 50_000, longitudinalMeters: 50_000)
                }
            }
        }
    }
}

final class SearchModel: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    let completer = MKLocalSearchCompleter()
    @Published var results: [MKLocalSearchCompletion] = []
    @Published var query = "" {
        didSet { completer.queryFragment = query }
    }

    override init() {
        super.init()
        completer.delegate = self
        completer.resultTypes = [.address, .pointOfInterest]
    }

    func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        results = completer.results
    }

    func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: Error) {
        results = []
    }

    func resolve(_ completion: MKLocalSearchCompletion) async -> MKMapItem? {
        let request = MKLocalSearch.Request(completion: completion)
        return try? await MKLocalSearch(request: request).start().mapItems.first
    }
}
