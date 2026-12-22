import ClickboardKit
import CoreMotion
import SwiftUI

/// Moves the pointer by pointing the iPhone, while a finger holds the pad.
struct AirMousePage: View {
    @Environment(RemoteClient.self) private var client
    @AppStorage(SettingsKey.airMouseSensitivity) private var sensitivity = 900.0
    @State private var isPointing = false

    var body: some View {
        VStack(spacing: 12) {
            if MotionSample.isAvailable {
                PressButton(title: isPointing ? "Pointing" : "Hold and Point") { pressed in
                    isPointing = pressed
                }
                .frame(maxHeight: .infinity)
                Text("Hold the pad and turn your iPhone to move the pointer. Let go to stop, so you can reposition your hand.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            } else {
                ContentUnavailableView(
                    "No Motion Sensors",
                    systemImage: "gyroscope",
                    description: Text("The air mouse needs a gyroscope, which this device doesn’t have.")
                )
            }
            MouseButtons()
        }
        .padding()
        .task(id: isPointing) {
            guard isPointing else { return }
            let screenRight = Self.currentScreenRight
            var last: TimeInterval?
            for await sample in MotionSample.updates() {
                defer { last = sample.timestamp }
                guard let last else { continue }
                let delta = PointerMath.airMouseDelta(
                    rotationRate: sample.rotationRate,
                    gravity: sample.gravity,
                    screenRight: screenRight,
                    interval: sample.timestamp - last,
                    sensitivity: sensitivity
                )
                if delta != (0, 0) {
                    client.send(.moveBy(dx: delta.dx, dy: delta.dy))
                }
            }
        }
        .onDisappear { isPointing = false }
    }

    /// Where the right edge of the user interface points, in the phone's coordinates. The
    /// phone's y-axis points to its top edge.
    private static var currentScreenRight: SIMD3<Double> {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
        return switch scene?.effectiveGeometry.interfaceOrientation {
        case .landscapeRight: [0, -1, 0]  // The top of the phone is on the left.
        case .landscapeLeft: [0, 1, 0]    // The top of the phone is on the right.
        default: [1, 0, 0]
        }
    }
}

/// One reading of how the iPhone is turning.
struct MotionSample: Sendable {
    var timestamp: TimeInterval
    /// Radians per second around the phone's axes.
    var rotationRate: SIMD3<Double>
    var gravity: SIMD3<Double>

    private static let manager = CMMotionManager()

    static var isAvailable: Bool { manager.isDeviceMotionAvailable }

    /// Readings 60 times a second, until the consuming task is cancelled.
    static func updates() -> AsyncStream<MotionSample> {
        AsyncStream(bufferingPolicy: .bufferingNewest(4)) { continuation in
            manager.deviceMotionUpdateInterval = 1 / 60
            manager.startDeviceMotionUpdates(to: .main) { motion, _ in
                guard let motion else { return }
                continuation.yield(MotionSample(
                    timestamp: motion.timestamp,
                    rotationRate: [motion.rotationRate.x, motion.rotationRate.y, motion.rotationRate.z],
                    gravity: [motion.gravity.x, motion.gravity.y, motion.gravity.z]
                ))
            }
            continuation.onTermination = { _ in
                Task { @MainActor in manager.stopDeviceMotionUpdates() }
            }
        }
    }
}
