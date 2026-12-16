import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct StardiveWidgetsBundle: WidgetBundle {
    var body: some Widget {
        StardiveLiveActivity()
    }
}

struct StardiveLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: StardiveActivityAttributes.self) { context in
            ExpandedCard(state: context.state, sessionID: context.attributes.sessionID)
                .padding(16)
                .activityBackgroundTint(.black.opacity(0.85))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    PhaseIcon(phase: context.state.phase)
                        .font(.title2)
                        .padding(.leading, 6)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.label)
                        .font(.headline)
                        .lineLimit(1)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    SessionButton(state: context.state, sessionID: context.attributes.sessionID)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Text(context.state.heard.isEmpty ? "Ending the session keeps iCTRL available." : context.state.heard)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 6)
                }
            } compactLeading: {
                PhaseIcon(phase: context.state.phase)
            } compactTrailing: {
                Text(context.state.countdown.map { "\(context.state.label) \($0)" } ?? context.state.label)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .frame(maxWidth: 92)
            } minimal: {
                PhaseIcon(phase: context.state.phase)
            }
            .keylineTint(phaseTint(for: context.state.phase))
        }
    }
}

private func phaseTint(for phase: StardiveActivityAttributes.Phase) -> Color {
    switch phase {
    case .listening: .cyan
    case .thinking: .indigo
    case .acting: .blue
    case .confirming: .orange
    case .done: .green
    case .error: .red
    }
}

private struct PhaseIcon: View {
    let phase: StardiveActivityAttributes.Phase

    var body: some View {
        Image(systemName: phase.symbol)
            .foregroundStyle(phaseTint(for: phase))
            .contentTransition(.symbolEffect(.replace))
    }
}

/// Cancel while a risky action counts down. End session never stops the iCTRL service.
private struct SessionButton: View {
    let state: StardiveActivityAttributes.ContentState
    let sessionID: String?

    var body: some View {
        if let seconds = state.countdown {
            Button(intent: CancelConfirmationIntent(sessionID: sessionID)) {
                Label("Cancel (\(seconds))", systemImage: "xmark")
                    .font(.caption.weight(.semibold))
            }
            .tint(.orange)
        } else {
            Button(intent: StopSessionIntent(sessionID: sessionID)) {
                Label("End session", systemImage: "stop.fill")
                    .font(.caption.weight(.semibold))
            }
            .tint(.red)
            .accessibilityHint("Turns off listening and keeps iCTRL available.")
        }
    }
}

private struct ExpandedCard: View {
    let state: StardiveActivityAttributes.ContentState
    let sessionID: String?

    var body: some View {
        HStack(spacing: 12) {
            PhaseIcon(phase: state.phase)
                .font(.title2)
            VStack(alignment: .leading, spacing: 2) {
                Text(state.label)
                    .font(.headline)
                    .foregroundStyle(.white)
                if !state.heard.isEmpty {
                    Text(state.heard)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.7))
                        .lineLimit(2)
                }
            }
            Spacer()
            SessionButton(state: state, sessionID: sessionID)
        }
    }
}
