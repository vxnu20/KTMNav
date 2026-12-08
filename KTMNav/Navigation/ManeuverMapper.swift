import Foundation

/// Maps a route step to a dash turn icon. MapKit gives only instruction text
/// (no maneuver enum), so: parse the words first (ported from the Android
/// app's `TurnIconHeuristic.parseManeuverFromText`), then fall back to the
/// turn angle measured on the route geometry.
enum ManeuverMapper {

    typealias Icon = BccuProtocol.TurnIcon

    static func icon(instruction: String, turnAngle: Double?, isFinal: Bool, leftHandTraffic: Bool) -> UInt8 {
        if isFinal { return Icon.end.rawValue }
        if let fromText = parse(instruction.lowercased(), leftHandTraffic: leftHandTraffic) { return fromText }
        if let a = turnAngle { return fromAngle(a).rawValue }
        return Icon.goStraight.rawValue
    }

    // MARK: Text

    static func parse(_ t: String, leftHandTraffic: Bool) -> UInt8? {
        guard !t.isEmpty else { return nil }
        let left = hasWord(t, "left")
        let right = hasWord(t, "right")

        if hasWord(t, "roundabout") || hasWord(t, "rotary") || hasWord(t, "traffic circle") {
            let exit = roundaboutExit(t) ?? 2
            return Icon.roundabout(exit: exit, leftHandTraffic: leftHandTraffic)
        }
        if t.contains("u-turn") || t.contains("u turn") || t.contains("uturn") || t.contains("make a u") {
            // No side in the text ("Make a U-turn"): U-turn across the road, which is to the right in left-hand traffic.
            return (right || (!left && leftHandTraffic) ? Icon.uturnRight : Icon.uturnLeft).rawValue
        }
        if (hasWord(t, "sharp") || hasWord(t, "hard")) && (left || right) {
            return (left ? Icon.heavyLeft : Icon.heavyRight).rawValue
        }
        if (hasWord(t, "slight") || hasWord(t, "bear")) && (left || right) {
            return (left ? Icon.lightLeft : Icon.lightRight).rawValue
        }
        if (hasWord(t, "keep") || hasWord(t, "stay")) && (left || right) {
            return (left ? Icon.keepLeft : Icon.keepRight).rawValue
        }
        if hasWord(t, "merge") {
            return (left ? Icon.enterHighwayLeftLane : Icon.enterHighwayRightLane).rawValue
        }
        if (hasWord(t, "exit") || hasWord(t, "ramp")) && (left || right) {
            return (left ? Icon.leaveHighwayLeftLane : Icon.leaveHighwayRightLane).rawValue
        }
        if hasWord(t, "ferry") { return Icon.ferry.rawValue }
        if t.hasPrefix("arrive") || t.contains("destination is") || t.contains("you have arrived") {
            return Icon.end.rawValue
        }
        if t.contains("turn left") || (left && hasWord(t, "turn")) { return Icon.quiteLeft.rawValue }
        if t.contains("turn right") || (right && hasWord(t, "turn")) { return Icon.quiteRight.rawValue }
        if hasWord(t, "straight") || hasWord(t, "continue") || hasWord(t, "head") || hasWord(t, "proceed") {
            return Icon.goStraight.rawValue
        }
        if left && !right { return Icon.quiteLeft.rawValue }
        if right && !left { return Icon.quiteRight.rawValue }
        return nil
    }

    private static func hasWord(_ t: String, _ w: String) -> Bool {
        t.range(of: "\\b\(NSRegularExpression.escapedPattern(for: w))\\b", options: .regularExpression) != nil
    }

    private static let ordinals: [(String, Int)] = [
        ("first", 1), ("second", 2), ("third", 3), ("fourth", 4), ("fifth", 5),
        ("sixth", 6), ("seventh", 7), ("eighth", 8),
    ]

    static func roundaboutExit(_ t: String) -> Int? {
        if let r = t.range(of: "\\b(\\d{1,2})(st|nd|rd|th)\\b", options: .regularExpression) {
            let digits = t[r].prefix { $0.isNumber }
            return Int(digits)
        }
        for (word, n) in ordinals where hasWord(t, word) { return n }
        return nil
    }

    // MARK: Geometry

    /// Signed turn angle in degrees, positive = right.
    static func fromAngle(_ a: Double) -> Icon {
        let m = abs(a)
        let right = a > 0
        switch m {
        case ..<20: return .goStraight
        case ..<45: return right ? .lightRight : .lightLeft
        case ..<135: return right ? .quiteRight : .quiteLeft
        case ..<165: return right ? .heavyRight : .heavyLeft
        default: return right ? .uturnRight : .uturnLeft
        }
    }
}
