import ClickboardKit
import SwiftUI

/// A trackpad that works like a Mac's, with mouse buttons below it.
struct TrackpadPage: View {
    @Environment(RemoteClient.self) private var client
    @AppStorage(SettingsKey.trackpadSpeed) private var trackpadSpeed = 1.5
    @AppStorage(SettingsKey.scrollSpeed) private var scrollSpeed = 1.0
    @AppStorage(SettingsKey.naturalScrolling) private var naturalScrolling = true
    @AppStorage(SettingsKey.haptics) private var haptics = true
    @State private var isDragging = false
    @State private var taps = 0

    var body: some View {
        VStack(spacing: 12) {
            TrackpadSurface { event in
                handle(event)
            }
            .overlay {
                VStack(spacing: 6) {
                    Text("Tap to click. Tap with two fingers to right-click.")
                    Text("Drag two fingers to scroll. Touch and hold, then move, to drag.")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding()
                .allowsHitTesting(false)
            }
            .glassEffect(.regular.tint(isDragging ? .accentColor.opacity(0.25) : nil), in: .rect(cornerRadius: 28))
            .accessibilityElement()
            .accessibilityLabel("Trackpad")
            .accessibilityAddTraits(.allowsDirectInteraction)

            MouseButtons()
        }
        .padding()
        .sensoryFeedback(.impact(weight: .light), trigger: taps) { _, _ in haptics }
        .sensoryFeedback(.impact(weight: .medium), trigger: isDragging) { _, _ in haptics }
    }

    private func handle(_ event: TrackpadSurface.Event) {
        switch event {
        case .move(let delta):
            let pointer = PointerMath.trackpadDelta(dx: delta.width, dy: delta.height, speed: trackpadSpeed)
            client.send(.moveBy(dx: pointer.dx, dy: pointer.dy))
        case .scroll(let delta):
            let scale = scrollSpeed * (naturalScrolling ? 1 : -1)
            client.send(.scroll(dx: delta.width * scale, dy: delta.height * scale))
        case .tap(let fingers):
            taps += 1
            client.send(.mouse(button: fingers == 1 ? .left : .right, action: .click))
        case .dragBegan:
            isDragging = true
            client.send(.mouse(button: .left, action: .press))
        case .dragEnded:
            isDragging = false
            client.send(.mouse(button: .left, action: .release))
        }
    }
}

/// Reports trackpad gestures. It reads touches directly, because it needs to know how many
/// fingers are down at every moment, which SwiftUI's gestures don't say.
struct TrackpadSurface: UIViewRepresentable {
    enum Event {
        /// One finger moved.
        case move(CGSize)
        /// Two or more fingers moved together.
        case scroll(CGSize)
        /// One or two fingers touched briefly without moving.
        case tap(fingers: Int)
        /// One finger rested on the surface. Movements until ``dragEnded`` drag.
        case dragBegan
        case dragEnded
    }

    let onEvent: (Event) -> Void

    func makeUIView(context: Context) -> TouchView {
        let view = TouchView()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: TouchView, context: Context) {
        view.onEvent = onEvent
    }

    static func dismantleUIView(_ view: TouchView, coordinator: ()) {
        view.cancelGesture()
    }

    final class TouchView: UIView {
        var onEvent: ((Event) -> Void)?

        private var active: Set<UITouch> = []
        private var startTime: TimeInterval = 0
        private var maximumFingers = 0
        private var distance: CGFloat = 0
        private var touchCenter = CGPoint.zero
        private var isDragging = false
        private var hold: Task<Void, Never>?

        private static let tapDistance: CGFloat = 10
        private static let tapDuration: TimeInterval = 0.3

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            if active.isEmpty {
                startTime = touches.first?.timestamp ?? 0
                maximumFingers = 0
                distance = 0
                startHoldTimer()
            }
            active.formUnion(touches)
            maximumFingers = max(maximumFingers, active.count)
            touchCenter = centroid()
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            let newCenter = centroid()
            let delta = CGSize(width: newCenter.x - touchCenter.x, height: newCenter.y - touchCenter.y)
            touchCenter = newCenter
            distance += hypot(delta.width, delta.height)
            guard delta != .zero else { return }
            switch PointerMath.trackpadMovement(
                fingers: active.count, maximumFingers: maximumFingers, distance: distance, isDragging: isDragging
            ) {
            case .pointer: onEvent?(.move(delta))
            case .scroll: onEvent?(.scroll(delta))
            case nil: break
            }
        }

        override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
            end(touches, allowTap: true)
        }

        override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
            end(touches, allowTap: false)
        }

        /// Releases the mouse button if the view goes away in the middle of a drag.
        func cancelGesture() {
            end(active, allowTap: false)
        }

        private func end(_ touches: Set<UITouch>, allowTap: Bool) {
            active.subtract(touches)
            guard active.isEmpty else {
                // The remaining fingers have a different centre. Measure from there.
                touchCenter = centroid()
                return
            }
            hold?.cancel()
            hold = nil
            if isDragging {
                isDragging = false
                onEvent?(.dragEnded)
            } else if allowTap, let time = touches.first?.timestamp,
                      time - startTime < Self.tapDuration, distance < Self.tapDistance, maximumFingers <= 2 {
                onEvent?(.tap(fingers: maximumFingers))
            }
        }

        private func startHoldTimer() {
            hold?.cancel()
            hold = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, let self,
                      active.count == 1, maximumFingers == 1, distance < Self.tapDistance else { return }
                isDragging = true
                onEvent?(.dragBegan)
            }
        }

        private func centroid() -> CGPoint {
            guard !active.isEmpty else { return .zero }
            let points = active.map { $0.location(in: self) }
            return CGPoint(
                x: points.map(\.x).reduce(0, +) / CGFloat(points.count),
                y: points.map(\.y).reduce(0, +) / CGFloat(points.count)
            )
        }
    }
}
