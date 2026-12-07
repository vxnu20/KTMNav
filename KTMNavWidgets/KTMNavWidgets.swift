import ActivityKit
import SwiftUI
import WidgetKit

@main
struct KTMNavWidgets: WidgetBundle {
    var body: some Widget {
        NavLiveActivity()
    }
}

/// Turn-by-turn on the lock screen and in the Dynamic Island while navigating.
struct NavLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: NavActivityAttributes.self) { context in
            LockScreenView(destination: context.attributes.destinationName, state: context.state)
                .activityBackgroundTint(Color.black.opacity(0.8))
                .activitySystemActionForegroundColor(.orange)
        } dynamicIsland: { context in
            let s = context.state
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: s.symbol)
                        .font(.system(size: 36, weight: .bold))
                        .foregroundStyle(.orange)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(s.distance)
                        .font(.title2.bold())
                        .monospacedDigit()
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(s.instruction)
                            .font(.headline)
                            .lineLimit(2)
                        if !s.arrived {
                            Text(tripLine(s))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            } compactLeading: {
                Image(systemName: s.symbol)
                    .foregroundStyle(.orange)
            } compactTrailing: {
                Text(s.distance)
                    .monospacedDigit()
                    .frame(maxWidth: 64)
            } minimal: {
                Image(systemName: s.symbol)
                    .foregroundStyle(.orange)
            }
            .keylineTint(.orange)
        }
    }
}

private func tripLine(_ s: NavActivityAttributes.ContentState) -> String {
    [s.eta.isEmpty ? nil : "Arrive \(s.eta)", s.remaining.isEmpty ? nil : s.remaining]
        .compactMap { $0 }
        .joined(separator: " · ")
}

private struct LockScreenView: View {
    let destination: String
    let state: NavActivityAttributes.ContentState

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: state.symbol)
                .font(.system(size: 40, weight: .bold))
                .foregroundStyle(.orange)
                .frame(width: 52)
            VStack(alignment: .leading, spacing: 3) {
                if !state.distance.isEmpty {
                    Text(state.distance)
                        .font(.title.bold())
                        .monospacedDigit()
                }
                Text(state.instruction)
                    .font(.headline)
                    .lineLimit(2)
                Text(state.arrived ? destination : "\(destination) · \(tripLine(state))")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.white)
        .padding()
    }
}
