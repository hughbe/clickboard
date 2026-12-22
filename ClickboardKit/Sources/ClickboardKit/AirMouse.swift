import Foundation

/// Turns the phone's rotation into pointer movements, so that turning the phone left or right
/// moves the pointer sideways, and tilting it moves the pointer up or down.
///
/// Both directions are measured against gravity, so they stay level when the phone is raised,
/// or rolled a little in the user's hand.
public struct AirMouse: Sendable {
    /// One reading of how the phone is turning, in the phone's own coordinates.
    public struct Reading: Sendable {
        /// When the reading was taken, in seconds.
        public var timestamp: TimeInterval
        /// The rotation rate from Core Motion's device motion, in radians per second.
        public var rotationRate: SIMD3<Double>
        /// The direction of gravity from the same device motion.
        public var gravity: SIMD3<Double>

        public init(timestamp: TimeInterval, rotationRate: SIMD3<Double>, gravity: SIMD3<Double>) {
            self.timestamp = timestamp
            self.rotationRate = rotationRate
            self.gravity = gravity
        }
    }

    /// Turning more slowly than this, in radians per second, moves the pointer less than usual.
    ///
    /// It holds the pointer steady when the phone is still, although the sensor never reads
    /// exactly zero. The effect fades in, because ignoring slow turns altogether would make it
    /// impossible to move the pointer a short distance with care.
    static let steadySpeed = 0.03
    /// The longest gap between readings to fill in, in seconds. After a longer one, such as when
    /// the app was in the background, the pointer must not jump.
    static let longestGap = 0.25

    private var last: (timestamp: TimeInterval, turn: SIMD2<Double>)?

    public init() {}

    /// The pointer movement since the previous reading, in points. Positive values move right
    /// and down.
    ///
    /// Pass every reading, including those taken while the pointer shouldn't move, so that the
    /// first movement afterwards starts from the right moment.
    ///
    /// - Parameters:
    ///   - reading: The new reading.
    ///   - screenRight: The direction of the right edge of the user interface, in the phone's
    ///     coordinates. It depends on which way round the user holds the phone.
    ///   - sensitivity: How many points the pointer moves when the phone turns one radian.
    public mutating func movement(
        for reading: Reading,
        screenRight: SIMD3<Double> = [1, 0, 0],
        sensitivity: Double
    ) -> (dx: Double, dy: Double) {
        let turn = Self.turn(for: reading, screenRight: screenRight)
        defer { last = (reading.timestamp, turn) }
        guard let last else { return (0, 0) }
        let interval = reading.timestamp - last.timestamp
        guard interval > 0, interval <= Self.longestGap else { return (0, 0) }

        // The average of both readings stays accurate when some in between were lost.
        let average = (last.turn + turn) / 2
        let speed = (average * average).sum().squareRoot()
        let distance = average * min(speed / Self.steadySpeed, 1) * interval * sensitivity
        return (distance.x, distance.y)
    }

    /// How fast the phone is turning to the right (x) and tilting down (y), in radians per second.
    private static func turn(for reading: Reading, screenRight: SIMD3<Double>) -> SIMD2<Double> {
        let gravityLength = (reading.gravity * reading.gravity).sum().squareRoot()
        guard gravityLength > 0.1 else { return .zero }
        let down = reading.gravity / gravityLength

        // Turning left is a positive rotation around "up", so a negative one around "down".
        let right = (reading.rotationRate * down).sum()

        // The phone tilts around the level line closest to the right edge of the screen. Using
        // the edge itself would move the pointer up or down during a level turn whenever the
        // phone is rolled in the user's hand.
        let level = screenRight - down * (screenRight * down).sum()
        let levelLength = (level * level).sum().squareRoot()
        // With the phone on its side edge, that line has no clear direction. Fade out before then.
        let certainty = min(max((levelLength - 0.125) / 0.125, 0), 1)
        guard certainty > 0 else { return [right, 0] }
        let up = (reading.rotationRate * level).sum() / levelLength * certainty
        return [right, -up]
    }
}
