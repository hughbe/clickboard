import ClickboardKit
import SwiftUI

/// A trackpad that works like a Mac's, with mouse buttons below it.
struct TrackpadPage: View {
    @State private var isDragging = false
    @State private var isShowingScreen = false

    var body: some View {
        VStack(spacing: 12) {
            // Above the trackpad and not on it, because VoiceOver passes every touch there to the trackpad.
            Button { isShowingScreen = true } label: {
                Label("Show Screen", systemImage: "display")
                    .frame(maxWidth: .infinity, minHeight: 28)
            }
            .buttonStyle(.glass)

            Trackpad(isDragging: $isDragging)
            .overlay {
                Text("Tap to click. Scroll with two fingers.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .allowsHitTesting(false)
            }
            .glassEffect(.regular.tint(isDragging ? .accentColor.opacity(0.25) : nil), in: .rect(cornerRadius: 28))

            MouseButtons()
        }
        .padding()
        .fullScreenCover(isPresented: $isShowingScreen) { ScreenView() }
    }
}

/// A surface that controls the Mac's pointer.
struct Trackpad: View {
    @Environment(RemoteClient.self) private var client
    @AppStorage(SettingsKey.trackpadSpeed) private var trackpadSpeed = 1.5
    @AppStorage(SettingsKey.scrollSpeed) private var scrollSpeed = 1.0
    @AppStorage(SettingsKey.naturalScrolling) private var naturalScrolling = true
    @AppStorage(SettingsKey.haptics) private var haptics = true
    /// Whether the user is dragging after touching and holding.
    @Binding var isDragging: Bool
    /// Called with how much larger to make the picture, as two fingers move apart or together. If this
    /// is `nil`, two fingers always scroll.
    var onZoom: ((Double) -> Void)?
    /// Returns the command that puts the pointer under a finger, or `nil` to leave the pointer where it is.
    /// The second value says whether the finger is dragging something already.
    var pointerCommand: ((CGPoint, Bool) -> RemoteCommand?)?
    /// Called when the user moves the pointer without touching the place that it goes to.
    var onPointerMove: () -> Void = {}
    @State private var taps = 0
    /// Whether the pointer follows the finger that drags.
    @State private var followsFinger = false

    var body: some View {
        TrackpadSurface(recognizesZoom: onZoom != nil) { event in
            handle(event)
        }
        .accessibilityElement()
        .accessibilityLabel("Trackpad")
        .accessibilityAddTraits(.allowsDirectInteraction)
        .sensoryFeedback(.impact(weight: .light), trigger: taps) { _, _ in haptics }
        .sensoryFeedback(.impact(weight: .medium), trigger: isDragging) { _, _ in haptics }
    }

    private func handle(_ event: TrackpadSurface.Event) {
        switch event {
        case .move(let delta, let location):
            if isDragging, followsFinger, let command = pointerCommand?(location, true) {
                client.send(command)
                return
            }
            onPointerMove()
            let pointer = PointerMath.trackpadDelta(dx: delta.width, dy: delta.height, speed: trackpadSpeed)
            client.send(.moveBy(dx: pointer.dx, dy: pointer.dy))
        case .scroll(let delta):
            let scale = scrollSpeed * (naturalScrolling ? 1 : -1)
            client.send(.scroll(dx: delta.width * scale, dy: delta.height * scale))
        case .tap(let fingers, let location):
            taps += 1
            if let command = pointerCommand?(location, false) { client.send(command) }
            client.send(.mouse(button: fingers == 1 ? .left : .right, action: .click))
        case .dragBegan(let location):
            isDragging = true
            let command = pointerCommand?(location, false)
            followsFinger = command != nil
            if let command { client.send(command) }
            client.send(.mouse(button: .left, action: .press))
        case .dragEnded:
            isDragging = false
            client.send(.mouse(button: .left, action: .release))
        case .zoom(let factor):
            onZoom?(factor)
        case .swipe(let swipe):
            taps += 1
            client.send(.key(swipe.key, modifiers: [.control]))
        }
    }
}

/// Reports trackpad gestures. It reads touches directly, because it needs to know how many
/// fingers are down at every moment, which SwiftUI's gestures don't say.
struct TrackpadSurface: UIViewRepresentable {
    enum Event {
        /// One finger moved, and where it is now.
        case move(CGSize, at: CGPoint)
        /// Two fingers moved together.
        case scroll(CGSize)
        /// One or two fingers touched briefly without moving. The point is between them.
        case tap(fingers: Int, at: CGPoint)
        /// One finger rested on the surface. Movements until ``dragEnded`` drag.
        case dragBegan(at: CGPoint)
        case dragEnded
        /// Two fingers moved apart or together. The distance between them was multiplied by the factor.
        case zoom(Double)
        /// Three or more fingers moved in one direction. Reported once, until all fingers have been lifted.
        case swipe(PointerMath.Swipe)
    }

    var recognizesZoom = false
    let onEvent: (Event) -> Void

    func makeUIView(context: Context) -> TouchView {
        let view = TouchView()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .clear
        return view
    }

    func updateUIView(_ view: TouchView, context: Context) {
        view.recognizesZoom = recognizesZoom
        view.onEvent = onEvent
    }

    static func dismantleUIView(_ view: TouchView, coordinator: ()) {
        view.cancelGesture()
    }

    final class TouchView: UIView {
        var onEvent: ((Event) -> Void)?
        var recognizesZoom = false

        private var active: Set<UITouch> = []
        private var startTime: TimeInterval = 0
        private var maximumFingers = 0
        private var distance: CGFloat = 0
        private var touchCenter = CGPoint.zero
        /// The point between the fingers when the last of them touched the surface.
        private var tapLocation = CGPoint.zero
        private var isDragging = false
        private var hold: Task<Void, Never>?
        /// What two fingers are doing, once that is clear, on a surface that recognizes zooming.
        private var pairGesture: PointerMath.TwoFingerGesture?
        private var startSpread: CGFloat = 0
        private var spread: CGFloat = 0
        /// How far the point between two fingers has moved.
        private var pairDistance: CGFloat = 0
        /// How far three fingers have moved.
        private var swipeTravel = CGSize.zero
        private var hasSwiped = false

        /// Turns off the system's three-finger gestures for undo, copy and paste.
        override var editingInteractionConfiguration: UIEditingInteractionConfiguration { .none }

        private static let tapDistance: CGFloat = 10
        private static let tapDuration: TimeInterval = 0.3

        override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
            if active.isEmpty {
                startTime = touches.first?.timestamp ?? 0
                maximumFingers = 0
                distance = 0
                pairGesture = nil
                swipeTravel = .zero
                hasSwiped = false
                startHoldTimer()
            }
            active.formUnion(touches)
            maximumFingers = max(maximumFingers, active.count)
            touchCenter = centroid()
            if active.count == maximumFingers { tapLocation = touchCenter }
            if active.count == 2 {
                startSpread = currentSpread()
                spread = startSpread
                pairDistance = 0
            }
        }

        override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
            let newCenter = centroid()
            let delta = CGSize(width: newCenter.x - touchCenter.x, height: newCenter.y - touchCenter.y)
            touchCenter = newCenter
            distance += hypot(delta.width, delta.height)
            if maximumFingers > 2, !isDragging {
                guard active.count > 2, !hasSwiped else { return }
                swipeTravel.width += delta.width
                swipeTravel.height += delta.height
                if let swipe = PointerMath.swipe(dx: swipeTravel.width, dy: swipeTravel.height) {
                    hasSwiped = true
                    onEvent?(.swipe(swipe))
                }
                return
            }
            if recognizesZoom, active.count == 2, !isDragging {
                pairDistance += hypot(delta.width, delta.height)
                let newSpread = currentSpread()
                if pairGesture == nil {
                    pairGesture = PointerMath.twoFingerGesture(spreadChange: newSpread - startSpread, distance: pairDistance)
                    // Start from here, so that the picture doesn't jump.
                    spread = newSpread
                }
                switch pairGesture {
                case .zoom:
                    if spread > 0, newSpread > 0, newSpread != spread { onEvent?(.zoom(newSpread / spread)) }
                    spread = newSpread
                    return
                case .scroll: break
                case nil: return
                }
            }
            guard delta != .zero else { return }
            switch PointerMath.trackpadMovement(
                fingers: active.count, maximumFingers: maximumFingers, distance: distance, isDragging: isDragging
            ) {
            case .pointer: onEvent?(.move(delta, at: newCenter))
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
            } else if allowTap, pairGesture == nil, let time = touches.first?.timestamp,
                      time - startTime < Self.tapDuration, distance < Self.tapDistance, maximumFingers <= 2 {
                onEvent?(.tap(fingers: maximumFingers, at: tapLocation))
            }
        }

        private func startHoldTimer() {
            hold?.cancel()
            hold = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(450))
                guard !Task.isCancelled, let self,
                      active.count == 1, maximumFingers == 1, distance < Self.tapDistance else { return }
                isDragging = true
                onEvent?(.dragBegan(at: tapLocation))
            }
        }

        /// The distance between two fingers.
        private func currentSpread() -> CGFloat {
            let points = active.map { $0.location(in: self) }
            guard points.count == 2 else { return 0 }
            return hypot(points[0].x - points[1].x, points[0].y - points[1].y)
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
