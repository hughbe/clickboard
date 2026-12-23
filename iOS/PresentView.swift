import ClickboardKit
import SwiftUI

/// Changes slides, times the talk and moves the pointer. It covers the whole screen, so that nothing
/// else can be tapped by accident during a talk.
struct PresentView: View {
    @Environment(RemoteClient.self) private var client
    @Environment(\.dismiss) private var dismiss
    @AppStorage(SettingsKey.presentationTimer) private var timer = PresentationTimer()
    @Environment(\.verticalSizeClass) private var verticalSizeClass

    var body: some View {
        NavigationStack {
            Group {
                if verticalSizeClass == .compact {
                    HStack(spacing: 12) {
                        VStack(spacing: 12) {
                            TimerCard()
                            PointerControls()
                        }
                        SlideButtons()
                    }
                } else {
                    VStack(spacing: 12) {
                        TimerCard()
                        PointerControls()
                            .frame(maxHeight: 200)
                        SlideButtons()
                    }
                }
            }
            .padding()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(.black)
            .safeAreaInset(edge: .top) { ConnectionBanner() }
            .navigationTitle("Present")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                }
            }
        }
        // A dark screen doesn't light up the presenter's face in a dark room.
        .preferredColorScheme(.dark)
        .keepsScreenOn()
        .sendsAttachedKeyboard()
        .onAppear { LockScreenPresenter.shared.begin(on: client.state.name ?? "the Mac") }
        .onDisappear { LockScreenPresenter.shared.end() }
        .onChange(of: timer) { Task { await LockScreenPresenter.shared.update() } }
    }
}

/// The buttons for the next and previous slide. They press the arrow keys, which work in Keynote,
/// PowerPoint, Google Slides and full-screen PDFs.
private struct SlideButtons: View {
    @Environment(RemoteClient.self) private var client

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 12) {
                button("Previous", .leftArrow)
                    .frame(width: (proxy.size.width - 12) / 3)
                button("Next", .rightArrow)
            }
        }
        .disabled(!client.isConnected)
    }

    /// Acts when it is touched and not when it is let go, so that the slide changes at once.
    private func button(_ title: String, _ key: Key) -> some View {
        PressButton(title: title) { pressed in
            if pressed { client.send(.key(key)) }
        }
    }
}

/// Moves the pointer by turning the phone, and clicks, for example to play a video.
private struct PointerControls: View {
    @Environment(RemoteClient.self) private var client

    var body: some View {
        HStack(spacing: 12) {
            if MotionSensor.isAvailable {
                PointingPad()
            }
            PressButton(title: "Click") { pressed in
                client.send(.mouse(button: .left, action: pressed ? .press : .release))
            }
            .frame(maxWidth: MotionSensor.isAvailable ? 100 : .infinity)
        }
        .disabled(!client.isConnected)
    }
}

/// Shows how long the talk has lasted, or how much time is left. It works without a connection.
private struct TimerCard: View {
    @AppStorage(SettingsKey.presentationTimer) private var timer = PresentationTimer()
    @AppStorage(SettingsKey.haptics) private var haptics = true

    /// The lengths to choose from, in minutes.
    private static let limits = [5, 10, 15, 20, 30, 45, 60, 90]

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.25)) { context in
            // The timeline's date can be earlier than the tap that started the timer.
            let now = max(context.date, .now)
            let phase = timer.phase(at: now)
            VStack(spacing: 12) {
                VStack(spacing: 2) {
                    Text(timer.text(at: now))
                        .font(.system(size: 64, weight: .semibold, design: .rounded).monospacedDigit())
                        .foregroundStyle(color(for: phase))
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                    Text(caption(at: now))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
                HStack(spacing: 12) {
                    Button(startTitle, systemImage: timer.isRunning ? "pause.fill" : "play.fill") {
                        if timer.isRunning { timer.pause(at: .now) } else { timer.start(at: .now) }
                    }
                    if !timer.isReset, !timer.isRunning {
                        Button("Reset", systemImage: "arrow.counterclockwise") { timer.reset() }
                    }
                    Menu(limitTitle, systemImage: "timer") {
                        Picker("Length of the Talk", selection: $timer.limit) {
                            Text("No Limit").tag(TimeInterval?.none)
                            ForEach(Self.limits, id: \.self) { minutes in
                                Text("\(minutes) Minutes").tag(TimeInterval?.some(Double(minutes) * 60))
                            }
                        }
                    }
                }
                .buttonStyle(.glass)
                .lineLimit(1)
            }
            .sensoryFeedback(.warning, trigger: phase) { earlier, phase in
                haptics && timer.isRunning && phase > earlier
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .glassEffect(in: .rect(cornerRadius: 28))
    }

    private var startTitle: String {
        timer.isRunning ? "Pause" : timer.isReset ? "Start" : "Resume"
    }

    private var limitTitle: String {
        timer.limit.map { "\(Int($0 / 60)) min" } ?? "No Limit"
    }

    private func caption(at now: Date) -> String {
        if !timer.isRunning, !timer.isReset { return "Paused" }
        return switch timer.remaining(at: now) {
        case nil: "Elapsed"
        case let remaining? where remaining <= 0: "Over time"
        default: "Left"
        }
    }

    private func color(for phase: PresentationTimer.Phase) -> Color {
        switch phase {
        case .normal: .primary
        case .lastFiveMinutes: .orange
        case .lastMinute, .over: .red
        }
    }
}
