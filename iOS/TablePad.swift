import ClickboardKit
import SwiftUI

/// Moves the pointer by sliding the iPhone on a table, like a mouse.
struct TablePad: View {
    @Environment(RemoteClient.self) private var client
    @AppStorage(SettingsKey.tableSensitivity) private var sensitivity = SettingsKey.defaultTableSensitivity
    @State private var tracker = TableTracker()

    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: tracker.state == .settling ? "iphone.slash" : "computermouse")
                .font(.system(size: 44))
                .foregroundStyle(tracker.state == .settling ? .secondary : .primary)
            Text(title)
                .font(.headline)
            Text("Slide in short, quick strokes and pause between them. Lift your iPhone to reposition it.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            #if DEBUG
            RecordingControls(tracker: tracker)
            #endif
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            for await reading in MotionSensor.readings(perSecond: 100) {
                let movement = tracker.movement(for: reading.forTableMouse, sensitivity: sensitivity)
                if movement != (0, 0) {
                    client.send(.moveBy(dx: movement.dx, dy: movement.dy))
                }
            }
        }
        // Nobody touches the screen while sliding the phone, so it would lock itself.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = true }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
        MouseButtons { tracker.touched() }
    }

    private var title: String {
        switch tracker.state {
        case .settling: "Lay your iPhone flat and still"
        case .ready: "Ready"
        case .moving: "Moving"
        }
    }
}

/// Holds the table mouse, and tells the view only when its state changes.
@MainActor
@Observable
final class TableTracker {
    private(set) var state = TableMouse.State.settling
    @ObservationIgnored private var mouse = TableMouse()

    func movement(for reading: TableMouse.Reading, sensitivity: Double) -> (dx: Double, dy: Double) {
        #if DEBUG
        record(reading)
        #endif
        let movement = mouse.movement(for: reading, screenRight: AirMousePage.currentScreenRight, sensitivity: sensitivity)
        if state != mouse.state { state = mouse.state }
        return movement
    }

    /// Ignores the shake of a finger that touches or leaves the screen.
    func touched() {
        mouse.settle()
        state = mouse.state
    }

    #if DEBUG
    /// The longest recording, at 100 readings a second for a minute.
    private static let maximumCount = 6000
    private(set) var isRecording = false
    private(set) var recording: URL?
    @ObservationIgnored private var recorded: [TableMouse.Reading] = []

    func startRecording() {
        recorded = []
        recording = nil
        isRecording = true
    }

    func stopRecording() {
        isRecording = false
        let rows = recorded.map { reading in
            let a = reading.acceleration, r = reading.rotationRate
            return [reading.timestamp, a.x, a.y, a.z, r.x, r.y, r.z].map { "\($0)" }.joined(separator: ",")
        }
        let url = URL.temporaryDirectory.appending(path: "table-motion.csv")
        let text = (["time,ax,ay,az,rx,ry,rz"] + rows).joined(separator: "\n")
        recording = (try? text.write(to: url, atomically: true, encoding: .utf8)) == nil ? nil : url
    }

    private func record(_ reading: TableMouse.Reading) {
        guard isRecording else { return }
        recorded.append(reading)
        if recorded.count >= Self.maximumCount { stopRecording() }
    }
    #endif
}

#if DEBUG
/// Records the raw sensor readings to a file, for tuning ``TableMouse`` with real movements.
private struct RecordingControls: View {
    let tracker: TableTracker

    var body: some View {
        HStack {
            Button(tracker.isRecording ? "Stop Recording" : "Record Motion") {
                tracker.isRecording ? tracker.stopRecording() : tracker.startRecording()
            }
            if let recording = tracker.recording {
                ShareLink("Share", item: recording)
            }
        }
        .buttonStyle(.bordered)
        .padding(.top)
    }
}
#endif
