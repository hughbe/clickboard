import Foundation
import simd

/// A phone whose true movement is known, for checking the air mouse.
///
/// It turns through a path of attitudes and reports what Core Motion would: the rotation rate
/// and gravity in the phone's own coordinates. Both are derived from the attitudes alone, so
/// they don't depend on the code being tested.
///
/// In world coordinates z points up. With no rotation the phone lies face up.
struct SimulatedPhone {
    struct Sample {
        var time: Double
        var rotationRate: SIMD3<Double>
        var gravity: SIMD3<Double>
    }

    /// How the phone is held before it moves, in degrees.
    struct Hold: CustomStringConvertible {
        /// How far the top of the screen is raised. 0 is flat and 90 is upright.
        var raised = 0.0
        /// How far the phone is rolled to the right around the line it points along.
        var rolled = 0.0
        /// Which way up the interface is, as the direction of its right edge in the phone's
        /// coordinates.
        var screenRight: SIMD3<Double> = [1, 0, 0]

        var description: String { "raised \(Int(raised))°, rolled \(Int(rolled))°" }

        /// Turns the phone's coordinates into world coordinates.
        var attitude: simd_quatd {
            // Turns the phone's coordinates into the screen's, where x points right and y up.
            let toScreen = simd_quatd(angle: -atan2(screenRight.y, screenRight.x), axis: [0, 0, 1])
            return simd_quatd(angle: radians(raised), axis: [1, 0, 0])
                * simd_quatd(angle: radians(rolled), axis: [0, 1, 0])
                * toScreen
        }

        /// The level line that runs to the right of the user, around which the phone tilts.
        var levelRight: SIMD3<Double> {
            let right = attitude.act(screenRight)
            return simd_normalize([right.x, right.y, 0])
        }
    }

    static func radians(_ degrees: Double) -> Double { degrees * .pi / 180 }

    /// The readings while the phone follows `attitude`, a function of time in seconds.
    static func samples(duration: Double, rate: Double = 60, attitude: (Double) -> simd_quatd) -> [Sample] {
        (0...Int(duration * rate)).map { index in
            let time = Double(index) / rate
            // The average rate since the previous sample.
            let turn = (attitude(time - 1 / rate).inverse * attitude(time)).normalized
            let shortest = turn.real < 0 ? simd_quatd(vector: -turn.vector) : turn
            let angle = 2 * atan2(simd_length(shortest.imag), shortest.real)
            let axis = angle < 1e-12 ? SIMD3<Double>.zero : simd_normalize(shortest.imag)
            return Sample(
                time: time,
                rotationRate: axis * angle * rate,
                gravity: attitude(time).inverse.act([0, 0, -1])
            )
        }
    }

    /// The readings while the phone turns smoothly by `degrees` around a fixed world axis,
    /// starting and stopping gently as a hand does.
    static func turn(_ hold: Hold, by degrees: Double, around axis: SIMD3<Double>, duration: Double = 1) -> [Sample] {
        samples(duration: duration) { time in
            let t = min(max(time / duration, 0), 1)
            let progress = t * t * (3 - 2 * t)
            return simd_quatd(angle: radians(degrees) * progress, axis: axis) * hold.attitude
        }
    }
}

private func radians(_ degrees: Double) -> Double { SimulatedPhone.radians(degrees) }
