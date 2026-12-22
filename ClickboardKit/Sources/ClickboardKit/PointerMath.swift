import Foundation

/// Turns finger movements into pointer movements.
public enum PointerMath {
    /// Scales a trackpad movement, moving the pointer further for fast swipes than for slow
    /// ones, as a Mac trackpad does.
    ///
    /// - Parameters:
    ///   - dx: The finger's horizontal movement since the last update, in points.
    ///   - dy: The finger's vertical movement since the last update, in points.
    ///   - speed: The user's speed setting. 1 moves the pointer as far as the finger at low
    ///     speeds.
    /// - Returns: The pointer movement in points.
    public static func trackpadDelta(dx: Double, dy: Double, speed: Double) -> (dx: Double, dy: Double) {
        let distance = (dx * dx + dy * dy).squareRoot()
        // Slow movements stay precise; a fast flick moves up to three times further.
        let acceleration = 1 + min(distance / 12, 2)
        let scale = speed * acceleration
        return (dx * scale, dy * scale)
    }

    /// What moving fingers on the trackpad does.
    public enum TrackpadMovement: Sendable {
        case pointer, scroll
    }

    /// Decides whether a movement moves the pointer, scrolls or does nothing.
    ///
    /// - Parameters:
    ///   - fingers: The number of fingers that are down now.
    ///   - maximumFingers: The largest number that were down at once since the first one touched.
    ///   - distance: How far they have moved in that time, in points.
    ///   - isDragging: Whether the user is dragging after touching and holding.
    public static func trackpadMovement(
        fingers: Int,
        maximumFingers: Int,
        distance: Double,
        isDragging: Bool
    ) -> TrackpadMovement? {
        // Ignore the small movements in a tap, which would push the pointer off what the user
        // is clicking.
        guard distance > 3 else { return nil }
        if isDragging || maximumFingers == 1 { return .pointer }
        // Three fingers swipe. One finger left after scrolling is about to lift too, so it must not move
        // the pointer.
        return fingers == 2 && maximumFingers == 2 ? .scroll : nil
    }

    /// The direction that three fingers moved in.
    public enum Swipe: Sendable, CaseIterable {
        case up, down, left, right

        /// The key that does on the Mac what the swipe does on a Mac's own trackpad, when it is pressed
        /// with Control. These are the shortcuts for Mission Control, the windows of the app in front, and
        /// the desktops to the right and left.
        public var key: Key {
            switch self {
            case .up: .upArrow
            case .down: .downArrow
            // The fingers push the current desktop away, so the next one comes from the other side.
            case .left: .rightArrow
            case .right: .leftArrow
            }
        }
    }

    /// Decides which way three fingers swiped, or returns `nil` until they have moved far enough to tell.
    ///
    /// - Parameters:
    ///   - dx: How far the fingers have moved to the right, in points.
    ///   - dy: How far they have moved down, in points.
    public static func swipe(dx: Double, dy: Double) -> Swipe? {
        guard max(abs(dx), abs(dy)) >= 40 else { return nil }
        // A diagonal movement could mean either, so wait until one direction is clear.
        if abs(dx) > 1.5 * abs(dy) { return dx < 0 ? .left : .right }
        if abs(dy) > 1.5 * abs(dx) { return dy < 0 ? .up : .down }
        return nil
    }

    /// What two fingers on a surface that can zoom are doing.
    public enum TwoFingerGesture: Sendable {
        case scroll, zoom
    }

    /// Decides whether two fingers scroll or zoom, or returns `nil` until they have moved far enough to tell.
    ///
    /// - Parameters:
    ///   - spreadChange: How much further apart the fingers are than when both touched, in points.
    ///   - distance: How far the point between them has moved in that time, in points.
    public static func twoFingerGesture(spreadChange: Double, distance: Double) -> TwoFingerGesture? {
        if abs(spreadChange) > 16, abs(spreadChange) > distance { return .zoom }
        return distance > 12 ? .scroll : nil
    }
}
