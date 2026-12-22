import Foundation

/// Follows a phone that slides on a table, like a mouse.
///
/// A phone can't sense its position, only its acceleration. Adding acceleration up twice gives
/// the distance, but also turns tiny errors into large ones: a constant error grows with the
/// square of the time. This type keeps the errors small in these ways:
///
/// - **Resting reference.** While the phone lies still, it measures what the accelerometer reads.
///   That reading contains gravity, the sensor's bias, and any slope of the table or lean caused
///   by the camera, so subtracting it removes all of them.
/// - **Tilt tracking.** During a movement the gyroscope keeps the direction of gravity up to date,
///   so that a phone rocking on its camera isn't mistaken for one that slides.
/// - **Stops.** When the phone rests again its true speed is zero, so errors never carry over
///   from one stroke to the next.
/// - **Correction.** The speed that is left over at a stop is an error that built up during the
///   stroke. If it built up evenly, the distance is wrong by half that speed times the duration,
///   and the pointer moves back by that much.
///
/// Short, quick strokes with a rest in between are followed best. Slow movements stay below what
/// the sensor can tell from its errors.
public struct TableMouse: Sendable {
    /// One reading of the phone's sensors, in the phone's own coordinates.
    public struct Reading: Sendable, Equatable {
        /// When the reading was taken, in seconds.
        public var timestamp: TimeInterval
        /// What the accelerometer reads including gravity, in units of g, with Core Motion's
        /// signs: a phone lying face up reads (0, 0, -1).
        public var acceleration: SIMD3<Double>
        /// Radians per second.
        public var rotationRate: SIMD3<Double>

        public init(timestamp: TimeInterval, acceleration: SIMD3<Double>, rotationRate: SIMD3<Double>) {
            self.timestamp = timestamp
            self.acceleration = acceleration
            self.rotationRate = rotationRate
        }
    }

    public enum State: Sendable {
        /// Waiting for the phone to lie flat and still.
        case settling
        /// Lying still, ready to move.
        case ready
        case moving
    }

    static let gravity = 9.80665
    /// How much of the recent past is examined to find starts and stops, in seconds.
    static let windowLength = 0.12
    /// A stroke starts when the phone gains this speed within the window, in metres per second.
    /// Adding up the window hides the sensor's noise, and ignores a tap, which shakes the phone
    /// without moving it on.
    static let startSpeed = 0.005
    /// The phone can't be at rest if its acceleration varies by more than this, in m/s².
    static let loudestRest = 0.15
    /// Readings count as quiet up to this many times the variation of the quietest recent ones.
    static let quietFactor = 1.7
    /// The phone may be at rest if its acceleration is this close to the expected gravity, in m/s².
    static let restingOffset = 0.04
    /// The phone may be at rest if it turns more slowly than this, in radians per second.
    static let restingTurn = 0.05
    /// The leftover speed that is accepted as an error when the phone seems to have stopped, in
    /// metres per second: a fixed part, one for each second of the stroke, and one for each second
    /// that the readings have been steady. A phone gliding slowly also looks steady, but not for
    /// as long, so the evidence for a stop grows with time.
    static let speedError = (fixed: 0.008, perSecond: 0.015, perSteadySecond: 0.15)
    /// The phone is certainly at rest, whatever speed was calculated, once its readings have stayed
    /// the same for this long, in seconds.
    static let certainRest = 0.4
    /// How much the average reading may change during ``certainRest``, in m/s².
    static let restingChange = 0.02
    /// The longest stroke to follow, in seconds. Without a rest for this long the error is unknown,
    /// so the pointer stops until the phone lies still, instead of wandering off.
    static let longestStroke = 3.0
    /// A phone that tilts by more than this during a stroke was lifted, in radians.
    static let liftAngle = 4 * Double.pi / 180
    /// The longest gap between readings that can be filled in, in seconds.
    static let longestGap = 0.1

    fileprivate struct Sample {
        var time: TimeInterval
        /// In m/s².
        var acceleration: SIMD3<Double>
        var turn: SIMD3<Double>
    }

    /// What the sensors read while the phone lies still.
    fileprivate struct Rest {
        var acceleration: SIMD3<Double>
        var turn: SIMD3<Double>
        var count: Double

        mutating func add(_ sample: Sample) {
            // Averaging about two seconds follows slow changes, such as the sensor warming up.
            count = min(count + 1, 200)
            acceleration += (sample.acceleration - acceleration) / count
            turn += (sample.turn - turn) / count
        }
    }

    /// How long the average reading has stayed the same.
    fileprivate struct Steadiness {
        private var since: TimeInterval?
        private var acceleration = SIMD3<Double>.zero

        /// Takes the average reading at `time`, or `nil` if the readings vary too much to be at
        /// rest. Returns for how long the average hasn't changed by more than `change`.
        mutating func update(_ rest: Rest?, at time: TimeInterval, change: Double) -> TimeInterval {
            guard let rest else {
                since = nil
                return 0
            }
            guard let since, length(rest.acceleration - acceleration) < change else {
                since = time
                acceleration = rest.acceleration
                return 0
            }
            return time - since
        }
    }

    fileprivate struct Stroke {
        var rest: Rest
        /// What the accelerometer would read now if the phone weren't accelerating.
        var still: SIMD3<Double>
        var start: TimeInterval
        var velocity = SIMD3<Double>.zero
        var position = SIMD3<Double>.zero
        var steadiness = Steadiness()
    }

    private enum Phase {
        case settling
        case still(Rest, Steadiness)
        case moving(Stroke)
    }

    private var phase = Phase.settling
    private var window: [Sample] = []
    /// How much the acceleration varies while the phone lies still, in m/s².
    ///
    /// It is measured instead of fixed, because it depends on the sensor, the table and how
    /// steadily a hand rests on the phone. The limits below grow with it.
    private var noise = 0.02
    private var hasMeasuredNoise = false
    /// The part of the last correction that the pointer hasn't made yet, in metres.
    private var correction = SIMD3<Double>.zero

    public init() {}

    public var state: State {
        switch phase {
        case .settling: .settling
        case .still: .ready
        case .moving: .moving
        }
    }

    /// Ends the current stroke and waits for the phone to lie still.
    ///
    /// Call it when the user touches or lets go of the screen, which shakes the phone.
    public mutating func settle() {
        phase = .settling
        window = []
        correction = .zero
    }

    /// The pointer movement since the previous reading, in points. Positive values move right
    /// and down.
    ///
    /// - Parameters:
    ///   - reading: The new reading. Pass every one, 100 times a second if possible.
    ///   - screenRight: The direction of the right edge of the user interface, in the phone's
    ///     coordinates.
    ///   - sensitivity: How many points the pointer moves when the phone slides one metre.
    public mutating func movement(
        for reading: Reading,
        screenRight: SIMD3<Double> = [1, 0, 0],
        sensitivity: Double
    ) -> (dx: Double, dy: Double) {
        let distance = distance(for: Sample(
            time: reading.timestamp,
            acceleration: reading.acceleration * Self.gravity,
            turn: reading.rotationRate
        ))
        // The screen faces the user, so its top is a quarter turn to the left of its right edge.
        let screenTop = SIMD3(-screenRight.y, screenRight.x, 0)
        return (dot(distance, screenRight) * sensitivity, -dot(distance, screenTop) * sensitivity)
    }

    /// How far the phone slid since the previous reading, in metres in its own coordinates.
    private mutating func distance(for sample: Sample) -> SIMD3<Double> {
        defer { measureNoise() }
        if let last = window.last {
            let gap = sample.time - last.time
            if gap <= 0 || gap > Self.longestGap { settle() }
        }
        window.append(sample)
        var expired: [Sample] = []
        while let first = window.first, sample.time - first.time > Self.windowLength + 0.001 {
            expired.append(window.removeFirst())
        }

        // Spread a correction over a few readings, so that the pointer glides instead of jumping.
        let glide = correction * 0.3
        correction -= glide

        switch phase {
        case .settling:
            if let rest = quietRest(), Self.isFlat(rest.acceleration) { phase = .still(rest, Steadiness()) }
            return glide

        case .still(var rest, var steadiness):
            var stroke = Stroke(rest: rest, still: rest.acceleration, start: window[0].time)
            for (previous, next) in zip(window, window.dropFirst()) { stroke.advance(from: previous, to: next) }
            guard length(stroke.velocity) > startSpeed else {
                let now = quietRest()
                if steadiness.update(now, at: sample.time, change: restingChange) > Self.certainRest, let now, length(now.acceleration - rest.acceleration) > restingChange {
                    // The phone settled in a slightly different position.
                    rest = now
                } else if length(stroke.velocity) < startSpeed / 3 {
                    // Readings join the reference only after they leave the window, and only while
                    // there is no sign of a movement, so that a slow start doesn't spoil it.
                    expired.forEach { rest.add($0) }
                }
                phase = .still(rest, steadiness)
                return glide
            }
            // The stroke began inside the window. Catch up with the distance covered since then.
            phase = .moving(stroke)
            return glide + stroke.position

        case .moving(var stroke):
            let before = stroke.position
            if window.count > 1 { stroke.advance(from: window[window.count - 2], to: sample) }
            let moved = stroke.position - before

            if angle(stroke.still, stroke.rest.acceleration) > Self.liftAngle {
                settle()
                return glide
            }
            let duration = sample.time - stroke.start
            let rest = quietRest()
            let steady = stroke.steadiness.update(rest, at: sample.time, change: restingChange)
            if let rest {
                // A phone that glides evenly also looks quiet, and using its acceleration as the
                // resting reference would spoil everything after it. It has only stopped if the
                // speed that is left can be explained as an error, or if nothing changes for long.
                let explained = Self.speedError.fixed + Self.speedError.perSecond * duration
                    + Self.speedError.perSteadySecond * steady
                let hasStopped = length(rest.acceleration - stroke.still) < restingOffset
                    && length(stroke.velocity) < explained
                if hasStopped || steady > Self.certainRest {
                    correction -= stroke.velocity * duration / 2
                    phase = .still(rest, Steadiness())
                    return glide + moved
                }
            }
            if duration > Self.longestStroke {
                settle()
                return glide
            }
            phase = .moving(stroke)
            return glide + moved
        }
    }

    private var startSpeed: Double {
        // Noise adds up to this much speed within a window.
        let falseSpeed = noise * (Self.windowLength * 0.01).squareRoot()
        return max(Self.startSpeed, falseSpeed * 5)
    }
    private var restingOffset: Double { max(Self.restingOffset, noise) }
    private var restingChange: Double { max(Self.restingChange, noise * 1.2) }

    /// How much the acceleration varies within the window, in m/s², or `nil` if it isn't full yet.
    private var variation: Double? {
        guard let first = window.first, let last = window.last,
              last.time - first.time > Self.windowLength * 0.8 else { return nil }
        let count = Double(window.count)
        let average = window.reduce(SIMD3<Double>.zero) { $0 + $1.acceleration } / count
        return (window.reduce(0) { $0 + dot($1.acceleration - average, $1.acceleration - average) } / count).squareRoot()
    }

    /// Follows the quietest readings: down at once, and up by about 10% a second.
    private mutating func measureNoise() {
        guard let variation, variation < Self.loudestRest else { return }
        noise = hasMeasuredNoise ? min(noise * 1.001, variation) : variation
        noise = max(noise, 0.005)
        hasMeasuredNoise = true
    }

    /// The average of the window, if the phone seems to lie still in it.
    private func quietRest() -> Rest? {
        guard hasMeasuredNoise, let variation, variation < min(noise * Self.quietFactor, Self.loudestRest) else { return nil }
        let count = Double(window.count)
        let acceleration = window.reduce(SIMD3<Double>.zero) { $0 + $1.acceleration } / count
        let turn = window.reduce(SIMD3<Double>.zero) { $0 + $1.turn } / count
        guard length(turn) < Self.restingTurn else { return nil }
        return Rest(acceleration: acceleration, turn: turn, count: count)
    }

    /// Whether the phone lies face up, within about 15°.
    private static func isFlat(_ acceleration: SIMD3<Double>) -> Bool {
        acceleration.z < -0.966 * length(acceleration)
    }
}

extension TableMouse.Stroke {
    /// Adds the movement between two readings.
    fileprivate mutating func advance(from previous: TableMouse.Sample, to next: TableMouse.Sample) {
        let interval = next.time - previous.time
        let turn = (previous.turn + next.turn) / 2 - rest.turn
        let before = still
        still -= cross(turn, still) * interval
        // An accelerometer can't tell acceleration from gravity in the opposite direction, so
        // moving to the right reads the same as gravity pulling to the left.
        let acceleration = (before - previous.acceleration + still - next.acceleration) / 2
        let speed = velocity
        velocity += (acceleration - cross(turn, velocity)) * interval
        // The table stops the phone from moving up or down.
        let up = still / length(still)
        velocity -= up * dot(velocity, up)
        position += (speed + velocity) / 2 * interval
    }
}

private func dot(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { (a * b).sum() }
private func length(_ a: SIMD3<Double>) -> Double { dot(a, a).squareRoot() }
private func cross(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> SIMD3<Double> {
    [a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x]
}
private func angle(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
    atan2(length(cross(a, b)), dot(a, b))
}
