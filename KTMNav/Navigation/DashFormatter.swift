import Foundation

/// Formats navigation values to fit the dash's text slots
/// (distance 8 chars, road 32, ETA 8, remaining 8).
enum DashFormatter {

    static var usesMiles: Bool {
        Locale.current.measurementSystem == .us
    }

    /// Distance to the next turn, in steps that get coarser with distance (as the
    /// stock KTM / Garmin units do) so the dash doesn't tick on every GPS fix:
    /// 5 m below 50 m, 10 m to 200 m, 25 m to 500 m, 50 m to 1 km, then 0.1 km / 1 km.
    static func distance(_ meters: Double) -> String {
        if usesMiles {
            let feet = meters * 3.28084
            if feet < 1000 { return "\(Int((feet / 50).rounded()) * 50) ft" }
            let miles = meters / 1609.344
            return miles < 10 ? String(format: "%.1f mi", miles) : "\(Int(miles.rounded())) mi"
        }
        let m = max(meters, 0)
        let step: Double
        switch m {
        case ..<5: return "0 m"
        case ..<10: return "5 m"
        case ..<50: step = 5
        case ..<200: step = 10
        case ..<500: step = 25
        case ..<1000: step = 50
        default: return km(m)
        }
        let rounded = (m / step).rounded() * step
        return rounded >= 1000 ? km(rounded) : "\(Int(rounded)) m"
    }

    /// Remaining trip distance: coarser still (50 m below 1 km).
    static func remaining(_ meters: Double) -> String {
        if usesMiles { return distance(meters) }
        let m = max(meters, 0)
        if m < 1000 {
            let rounded = (m / 50).rounded() * 50
            return rounded >= 1000 ? km(rounded) : "\(Int(rounded)) m"
        }
        return km(m)
    }

    private static func km(_ meters: Double) -> String {
        let km = meters / 1000
        if km < 10 {
            let tenths = (km * 10).rounded() / 10
            if tenths < 10 { return String(format: "%.1f km", tenths) }
        }
        return "\(Int(km.rounded())) km"
    }

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeStyle = .short
        f.dateStyle = .none
        return f
    }()

    static func eta(_ date: Date) -> String {
        timeFormatter.string(from: date)
            .replacingOccurrences(of: "\u{202F}", with: " ") // narrow no-break space before AM/PM
    }

    /// Pull the road name out of a MapKit instruction ("Turn right onto MG Road" -> "MG Road").
    /// Falls back to the whole instruction when there is no road in it.
    static func road(from instruction: String) -> String {
        let patterns = [" onto ", " on to ", " toward ", " towards ", " on ", " to "]
        let lower = instruction.lowercased()
        for p in patterns {
            if let r = lower.range(of: p, options: .backwards) {
                let start = instruction.index(instruction.startIndex, offsetBy: lower.distance(from: lower.startIndex, to: r.upperBound))
                let road = instruction[start...].trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
                if !road.isEmpty, !["your left", "your right", "the left", "the right"].contains(road.lowercased()) {
                    return p.contains("toward") ? "to \(road)" : road
                }
            }
        }
        return instruction
    }
}
