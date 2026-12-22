import ClickboardKit
import SwiftUI

/// Moves the pointer by moving the iPhone.
struct AirMousePage: View {
    enum Mode: String, CaseIterable, Identifiable {
        case point, table

        var id: Self { self }
        var title: String {
            switch self {
            case .point: "Point"
            case .table: "Table"
            }
        }
    }

    @AppStorage(SettingsKey.airMouseMode) private var mode = Mode.point

    var body: some View {
        VStack(spacing: 12) {
            if MotionSensor.isAvailable {
                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                switch mode {
                case .point:
                    PointingPad()
                    Text("Hold the pad and turn your iPhone to move the pointer. Let go to stop, so you can reposition your hand.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    MouseButtons()
                case .table: TablePad()
                }
            } else {
                ContentUnavailableView(
                    "No Motion Sensors",
                    systemImage: "gyroscope",
                    description: Text("The air mouse needs a gyroscope, which this device doesn’t have.")
                )
                MouseButtons()
            }
        }
        .padding()
    }

    /// Where the right edge of the user interface points, in the phone's coordinates. The
    /// phone's y-axis points to its top edge.
    static var currentScreenRight: SIMD3<Double> {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return switch scene?.effectiveGeometry.interfaceOrientation {
        case .landscapeRight: [0, -1, 0]  // The top of the phone is on the left.
        case .landscapeLeft: [0, 1, 0]    // The top of the phone is on the right.
        default: [1, 0, 0]
        }
    }
}

/// Moves the pointer by turning the iPhone, while a finger holds the pad.
struct PointingPad: View {
    @Environment(RemoteClient.self) private var client
    @AppStorage(SettingsKey.airMouseSensitivity) private var sensitivity = SettingsKey.defaultAirMouseSensitivity
    @State private var isPointing = false

    var body: some View {
        PressButton(title: isPointing ? "Pointing" : "Hold and Point") { pressed in
            isPointing = pressed
        }
        .frame(maxHeight: .infinity)
        .task {
            // The sensors run for as long as the page is visible, because they take a moment to
            // start and the pointer should follow as soon as the pad is held.
            var airMouse = AirMouse()
            for await reading in MotionSensor.readings(perSecond: 60) {
                let movement = airMouse.movement(
                    for: reading.forAirMouse,
                    screenRight: AirMousePage.currentScreenRight,
                    sensitivity: sensitivity
                )
                if isPointing, movement != (0, 0) {
                    client.send(.moveBy(dx: movement.dx, dy: movement.dy))
                }
            }
        }
        .onDisappear { isPointing = false }
    }
}
