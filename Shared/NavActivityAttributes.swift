import ActivityKit
import Foundation

/// Data for the navigation Live Activity (lock screen + Dynamic Island).
/// Compiled into both the app (which starts and updates it) and the
/// KTMNavWidgets extension (which draws it). Strings arrive pre-formatted.
struct NavActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// SF Symbol for the next maneuver.
        var symbol: String
        /// Distance to the next maneuver, e.g. "350 m".
        var distance: String
        /// e.g. "Turn right onto MG Road".
        var instruction: String
        /// Arrival time, e.g. "6:42 PM".
        var eta: String
        /// Remaining trip distance, e.g. "12 km".
        var remaining: String
        var arrived: Bool
        var rerouting: Bool
    }

    var destinationName: String
}
