import Foundation

/// Turns finger and phone movements into pointer movements.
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
        // One finger left after scrolling is about to lift too, so it must not move the pointer.
        return fingers > 1 ? .scroll : nil
    }

    /// Turns the phone's rotation into a pointer movement, so that pointing the top of the
    /// phone at a spot moves the pointer there, however the phone is held.
    ///
    /// Turning left or right is measured around the direction of gravity, which stays
    /// vertical whatever angle the phone is tilted at. Tilting up or down is measured around
    /// the screen's horizontal axis.
    ///
    /// - Parameters:
    ///   - rotationRate: The rotation rate from Core Motion's device motion, in radians per
    ///     second, in the phone's coordinates.
    ///   - gravity: The gravity vector from the same device motion sample.
    ///   - screenRight: The direction of the right edge of the user interface, in the phone's
    ///     coordinates. It depends on which way round the user holds the phone.
    ///   - interval: The time since the previous sample, in seconds.
    ///   - sensitivity: How many points the pointer moves when the phone turns one radian.
    /// - Returns: The pointer movement in points. Positive values move right and down.
    public static func airMouseDelta(
        rotationRate: SIMD3<Double>,
        gravity: SIMD3<Double>,
        screenRight: SIMD3<Double> = [1, 0, 0],
        interval: Double,
        sensitivity: Double
    ) -> (dx: Double, dy: Double) {
        let gravityLength = (gravity * gravity).sum().squareRoot()
        guard gravityLength > 0.1 else { return (0, 0) }
        let down = gravity / gravityLength

        // Turning left is a positive rotation around "up", so a negative one around "down".
        var yaw = (rotationRate * down).sum()
        // Tilting the top of the screen up is a positive rotation around the axis that points right.
        var pitch = (rotationRate * screenRight).sum()

        // Ignore the slow drift of a phone held still.
        let deadZone = 0.03
        yaw = abs(yaw) < deadZone ? 0 : yaw
        pitch = abs(pitch) < deadZone ? 0 : pitch

        return (yaw * interval * sensitivity, -pitch * interval * sensitivity)
    }
}
