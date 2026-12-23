import ActivityKit
import AppIntents
import ClickboardKit
import SwiftUI
import WidgetKit

/// Shows the slide buttons and the timer on the Lock Screen and in the Dynamic Island.
struct PresentationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: PresentationAttributes.self) { context in
            VStack(spacing: 10) {
                Header(context: context)
                SlideButtons()
            }
            .padding(14)
            .activityBackgroundTint(.black.opacity(0.75))
            .activitySystemActionForegroundColor(.white)
            .environment(\.colorScheme, .dark)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.center) { Header(context: context) }
                DynamicIslandExpandedRegion(.bottom) { SlideButtons(cornerRadius: 28) }
            } compactLeading: {
                Image(systemName: "play.rectangle").foregroundStyle(.orange)
            } compactTrailing: {
                Clock(context: context).frame(maxWidth: 56)
            } minimal: {
                Image(systemName: "play.rectangle").foregroundStyle(.orange)
            }
            .keylineTint(.orange)
        }
    }

    private typealias Context = ActivityViewContext<PresentationAttributes>

    /// The timer with its button, and what went wrong if anything did.
    private struct Header: View {
        let context: Context

        var body: some View {
            HStack {
                VStack(alignment: .leading, spacing: 0) {
                    Clock(context: context)
                        .font(.system(size: 34, weight: .semibold, design: .rounded))
                    Text(context.state.failure ?? caption)
                        .font(.caption)
                        .foregroundStyle(context.state.failure == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                        .lineLimit(2)
                }
                Spacer()
                Button(intent: TogglePresentationTimerIntent()) {
                    Image(systemName: context.state.timer.isRunning ? "pause.fill" : "play.fill")
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.15), in: .circle)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(context.state.timer.isRunning ? "Pause the Timer" : "Start the Timer")
            }
        }

        private var caption: String {
            context.isOver ? "Over time" : "Presenting on \(context.attributes.macName)"
        }
    }

    private struct Clock: View {
        let context: Context

        var body: some View {
            Group {
                let timer = context.state.timer
                // The system updates these, so they stay right while the app sleeps.
                if let end = timer.clockDate, let limit = timer.limit, !context.isOver {
                    // It stops at 0:00, because the content may become stale a while after the time is up.
                    Text(timerInterval: end.addingTimeInterval(-limit)...end, countsDown: true)
                } else if let date = timer.clockDate {
                    Text(date, style: .timer)
                } else {
                    Text(timer.text(at: .now))
                }
            }
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.5)
            .foregroundStyle(context.isOver ? .red : .primary)
        }
    }

    private struct SlideButtons: View {
        /// The Dynamic Island cuts off corners that are less round than its own.
        var cornerRadius: CGFloat = 16

        var body: some View {
            HStack(spacing: 10) {
                button("Previous", "chevron.left", isNext: false)
                    .frame(maxWidth: 100)
                button("Next", "chevron.right", isNext: true)
            }
            .frame(height: 56)
        }

        private func button(_ title: String, _ symbol: String, isNext: Bool) -> some View {
            Button(intent: ChangeSlideIntent(isNext: isNext)) {
                Image(systemName: symbol)
                    .font(.title2.weight(.semibold))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(isNext ? AnyShapeStyle(.orange) : AnyShapeStyle(.white.opacity(0.15)), in: .rect(cornerRadius: cornerRadius))
                    .foregroundStyle(.white)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
        }
    }
}

private extension ActivityViewContext<PresentationAttributes> {
    /// Whether the talk is over its limit. The content becomes stale at that time, but iOS can show it late.
    var isOver: Bool { isStale || state.isOver }
}
