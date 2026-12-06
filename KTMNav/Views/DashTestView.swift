import SwiftUI

/// Bench tool: push test symbols and text to the dash. Lives in Settings › Testing.
struct DashTestView: View {
    @EnvironmentObject var bike: BikeConnection
    @State private var banner = "Hello from iOS"

    private let samples: [(String, UInt8)] = [
        ("Straight", BccuProtocol.TurnIcon.goStraight.rawValue),
        ("Left", BccuProtocol.TurnIcon.quiteLeft.rawValue),
        ("Right", BccuProtocol.TurnIcon.quiteRight.rawValue),
        ("Slight L", BccuProtocol.TurnIcon.lightLeft.rawValue),
        ("Sharp R", BccuProtocol.TurnIcon.heavyRight.rawValue),
        ("U-turn", BccuProtocol.TurnIcon.uturnLeft.rawValue),
        ("Rbt exit 2", BccuProtocol.TurnIcon.roundabout(exit: 2, leftHandTraffic: false)),
        ("Rbt 2 (LHT)", BccuProtocol.TurnIcon.roundabout(exit: 2, leftHandTraffic: true)),
        ("Finish", BccuProtocol.TurnIcon.end.rawValue),
    ]

    var body: some View {
        List {
            Section {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 100))], spacing: 10) {
                    ForEach(samples, id: \.1) { s in
                        Button {
                            bike.sendTest(icon: s.1, distance: "250 m", road: "Test: \(s.0)")
                        } label: {
                            VStack {
                                Image(systemName: TurnGlyph.symbol(for: s.1)).font(.title2)
                                Text(s.0).font(.caption)
                            }
                            .frame(maxWidth: .infinity, minHeight: 54)
                        }
                        .buttonStyle(.bordered)
                    }
                }
            } header: {
                Text("Turn arrows")
            } footer: {
                Text(bike.isAuthenticated ? "Connected. Tap an arrow to show it on the dash." : "Connect the bike first.")
            }

            Section("Banner message") {
                HStack {
                    TextField("Banner text", text: $banner)
                    Button("Send") { bike.showBanner(banner) }
                        .disabled(!bike.isAuthenticated)
                }
            }

            Section {
                Button("Clear dash", role: .destructive) { bike.clearDash() }
                    .disabled(!bike.isAuthenticated)
            }
        }
        .navigationTitle("Dash Test")
    }
}

/// Protocol / navigation log. Lives in Settings › Testing.
struct LogView: View {
    @ObservedObject private var log = AppLog.shared

    var body: some View {
        List {
            if log.lines.isEmpty {
                Text("Nothing logged yet.").foregroundStyle(.secondary)
            }
            ForEach(log.lines.reversed()) { line in
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(line.date.formatted(date: .omitted, time: .standard))  \(line.tag)")
                        .font(.caption2).foregroundStyle(.secondary)
                    Text(line.text).font(.caption.monospaced())
                }
            }
        }
        .navigationTitle("Connection Log")
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                ShareLink(item: log.exportText()) { Image(systemName: "square.and.arrow.up") }
                Button("Clear") { log.clear() }
            }
        }
    }
}

/// SF Symbol approximating each dash icon, for the phone UI only.
enum TurnGlyph {
    static func symbol(for icon: UInt8) -> String {
        typealias I = BccuProtocol.TurnIcon
        if (26...57).contains(icon) { return "arrow.triangle.turn.up.right.circle" }
        switch I(rawValue: icon) {
        case .goStraight, .keepMiddle, .headTo: return "arrow.up"
        case .quiteLeft: return "arrow.turn.up.left"
        case .quiteRight: return "arrow.turn.up.right"
        case .lightLeft, .keepLeft, .highwayKeepLeft, .leaveHighwayLeftLane: return "arrow.up.left"
        case .lightRight, .keepRight, .highwayKeepRight, .leaveHighwayRightLane: return "arrow.up.right"
        case .heavyLeft: return "arrow.down.left"
        case .heavyRight: return "arrow.down.right"
        case .uturnLeft, .uturnRight: return "arrow.uturn.down"
        case .enterHighwayLeftLane, .enterHighwayRightLane: return "arrow.merge"
        case .end: return "flag.checkered"
        case .start: return "location.north.fill"
        case .ferry: return "ferry"
        default: return "questionmark"
        }
    }
}
