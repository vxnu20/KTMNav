import Foundation

/// Formats navigation values to fit the dash's text slots
/// (distance 8 chars, road 32, ETA 8, remaining 8).
enum DashFormatter {

    static var usesMiles: Bool {
        Locale.current.measurementSystem == .us
    }

    static func distance(_ meters: Double) -> String {
        if usesMiles {
            let feet = meters * 3.28084
            if feet < 1000 { return "\(Int((feet / 50).rounded()) * 50) ft" }
            let miles = meters / 1609.344
            return miles < 10 ? String(format: "%.1f mi", miles) : "\(Int(miles.rounded())) mi"
        }
        if meters < 100 { return "\(max(0, Int((meters / 5).rounded()) * 5)) m" }
        let tens = Int((meters / 10).rounded()) * 10
        if tens < 1000 { return "\(tens) m" }
        let km = meters / 1000
        return km < 10 ? String(format: "%.1f km", km) : "\(Int(km.rounded())) km"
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
