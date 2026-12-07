import ActivityKit
import Foundation

/// Starts, updates and ends the navigation Live Activity (lock screen and
/// Dynamic Island). Driven by `NavigationEngine`; the UI lives in KTMNavWidgets.
final class LiveActivityController {

    typealias State = NavActivityAttributes.ContentState

    private var activity: Activity<NavActivityAttributes>?
    private var lastSent: State?
    private var lastSentAt = Date.distantPast
    /// Distance-only changes are sent at most this often; a new turn goes at once.
    private let minInterval: TimeInterval = 1

    init() {
        // Drop activities left over from a previous run (e.g. the app was killed mid-ride).
        Task {
            for old in Activity<NavActivityAttributes>.activities {
                await old.end(nil, dismissalPolicy: .immediate)
            }
        }
    }

    var isRunning: Bool { activity != nil }

    func start(destination: String, state: State) {
        guard activity == nil else { update(state); return }
        guard ActivityAuthorizationInfo().areActivitiesEnabled else {
            AppLog.log("Live", "Live Activities are turned off for KTM Nav in Settings")
            return
        }
        do {
            activity = try Activity.request(
                attributes: NavActivityAttributes(destinationName: destination),
                content: ActivityContent(state: state, staleDate: nil),
                pushType: nil
            )
            lastSent = state
            lastSentAt = Date()
            AppLog.log("Live", "Live Activity started")
        } catch {
            AppLog.log("Live", "!! Could not start Live Activity: \(error.localizedDescription)")
        }
    }

    func update(_ state: State) {
        guard let activity, state != lastSent else { return }
        let sameTurn = lastSent.map { $0.symbol == state.symbol && $0.instruction == state.instruction
            && $0.arrived == state.arrived && $0.rerouting == state.rerouting } ?? false
        if sameTurn, Date().timeIntervalSince(lastSentAt) < minInterval { return }
        lastSent = state
        lastSentAt = Date()
        Task { await activity.update(ActivityContent(state: state, staleDate: nil)) }
    }

    /// End the activity. With a final state it stays on the lock screen briefly.
    func end(final state: State? = nil, linger: TimeInterval = 0) {
        guard let activity else { return }
        self.activity = nil
        lastSent = nil
        let content = state.map { ActivityContent(state: $0, staleDate: nil) }
        let policy: ActivityUIDismissalPolicy = linger > 0 ? .after(Date().addingTimeInterval(linger)) : .immediate
        Task { await activity.end(content, dismissalPolicy: policy) }
        AppLog.log("Live", "Live Activity ended")
    }
}
