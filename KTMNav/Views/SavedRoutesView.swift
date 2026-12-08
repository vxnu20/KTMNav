import SwiftUI
import MapKit

/// All saved routes: tap to open (fresh options, saved one preselected), swipe to delete, rename.
struct SavedRoutesView: View {
    @EnvironmentObject var saved: SavedRoutesStore
    @EnvironmentObject var nav: NavigationEngine
    @State private var showRide = false
    @State private var renaming: SavedRoute?
    @State private var draftName = ""

    var body: some View {
        List {
            if saved.routes.isEmpty {
                ContentUnavailableView(
                    "No saved routes",
                    systemImage: "bookmark",
                    description: Text("Choose a route in Navigate and tap Save to keep it here.")
                )
                .listRowBackground(Color.clear)
            }
            ForEach(saved.routes) { route in
                Button { open(route) } label: { SavedRouteRow(route: route) }
                    .buttonStyle(.plain)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { saved.delete(route.id) } label: {
                            Label("Delete", systemImage: "trash")
                        }
                        Button {
                            draftName = route.name
                            renaming = route
                        } label: {
                            Label("Rename", systemImage: "pencil")
                        }
                        .tint(.orange)
                    }
                    .contextMenu {
                        Button { open(route) } label: { Label("Navigate", systemImage: "location.north.fill") }
                        Button {
                            draftName = route.name
                            renaming = route
                        } label: { Label("Rename", systemImage: "pencil") }
                        Button(role: .destructive) { saved.delete(route.id) } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
            }
        }
        .navigationTitle("Saved Routes")
        .toolbar {
            if !saved.routes.isEmpty { EditButton() }
        }
        .navigationDestination(isPresented: $showRide) { RideView() }
        .alert("Rename route", isPresented: Binding(
            get: { renaming != nil },
            set: { if !$0 { renaming = nil } }
        )) {
            TextField("Name", text: $draftName)
                .textInputAutocapitalization(.words)
            Button("Save") {
                if let r = renaming { saved.rename(r.id, to: draftName) }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
    }

    private func open(_ route: SavedRoute) {
        nav.navigate(to: route)
        showRide = true
    }
}

/// One saved route: name, destination, distance / time and road summary.
struct SavedRouteRow: View {
    let route: SavedRoute

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "bookmark.fill")
                .font(.title3)
                .foregroundStyle(.orange)
                .frame(width: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(route.name).font(.headline).lineLimit(1)
                Text(route.destinationName)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Text(details)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .font(.footnote.bold())
                .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private var details: String {
        var parts = [DashFormatter.remaining(route.distance), RouteText.duration(route.expectedTravelTime)]
        if !route.via.isEmpty { parts.append("via \(route.via)") }
        if route.stopCount > 0 { parts.append("\(route.stopCount) stop\(route.stopCount == 1 ? "" : "s")") }
        if route.viaCount > 0 { parts.append("\(route.viaCount) via point\(route.viaCount == 1 ? "" : "s")") }
        return parts.joined(separator: " · ")
    }
}

/// Home-screen card for the most recently saved route.
struct LastSavedRouteCard: View {
    let route: SavedRoute
    let onStart: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label("Last saved route", systemImage: "bookmark.fill")
                .font(.caption.bold())
                .foregroundStyle(.orange)
            SavedRouteRow(route: route)
            Button(action: onStart) {
                Label("Ride this route", systemImage: "location.north.fill")
                    .font(.subheadline.bold())
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
        .padding()
        .background(.background.secondary, in: RoundedRectangle(cornerRadius: 16))
    }
}
