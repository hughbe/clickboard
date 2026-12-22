@testable import ClickboardKit
import Foundation
import simd

/// A phone that slides on a table, with a known path and imperfect sensors.
struct SimulatedTable {
    /// One slide from rest to rest, as a hand makes it: gently faster, then gently slower.
    struct Slide {
        /// Metres to the right and away from the user.
        var distance: SIMD2<Double>
        var duration: Double
        /// How long the phone rests afterwards, in seconds.
        var rest = 0.4
    }

    /// How imperfect the sensors and the table are. The defaults are assumptions based on typical
    /// phone sensors, not measurements of an iPhone.
    struct Flaws {
        /// Random noise in each accelerometer reading, in g.
        var noise = 0.0012
        /// A constant error of the accelerometer, in g.
        var bias: SIMD3<Double> = [0.006, -0.004, 0.005]
        /// How far the table and the camera's bump make the phone lean, in degrees.
        var lean = 1.0
        /// How far the phone rocks during a slide, in degrees.
        var rocking = 0.15
        /// How much sliding shakes the phone, in g for each metre per second.
        var roughness = 0.03
        /// How far the hand turns the phone during a slide, in degrees.
        var twist = 4.0

        static let none = Flaws(noise: 0, bias: .zero, lean: 0, rocking: 0, roughness: 0, twist: 0)
    }

    var flaws = Flaws()
    var rate = 100.0

    /// The readings for a rest of half a second followed by `slides`, and how far the phone has
    /// really moved at each of them, in metres.
    ///
    /// Like a mouse, the movement is measured in the phone's own directions: if the hand has
    /// turned the phone, sliding it towards its top edge still counts as moving up.
    func run(_ slides: [Slide], seed: UInt64 = 1) -> (readings: [TableMouse.Reading], positions: [SIMD2<Double>]) {
        var random = SeededRandom(state: seed)
        var starts: [Double] = [], clock = 0.5
        for slide in slides { starts.append(clock); clock += slide.duration + slide.rest }

        /// The slide under way at `time`, and how much of its duration has passed.
        func progress(_ index: Int, _ time: Double) -> Double {
            min(max((time - starts[index]) / slides[index].duration, 0), 1)
        }
        func position(_ time: Double) -> SIMD2<Double> {
            slides.indices.reduce(.zero) { sum, index in
                let t = progress(index, time)
                // The smoothest path between two points, which hand movements resemble.
                return sum + slides[index].distance * (t * t * t * (10 + t * (-15 + 6 * t)))
            }
        }
        func attitude(_ time: Double) -> simd_quatd {
            // Twists and rocks are back where they started when the slide ends.
            let wave = slides.indices.reduce(0.0) { sum, index in
                let t = progress(index, time)
                return sum + pow(sin(.pi * t), 2) * (index.isMultiple(of: 2) ? 1 : -1)
            }
            return simd_quatd(angle: SimulatedPhone.radians(flaws.twist) * wave, axis: [0, 0, 1])
                * simd_quatd(angle: SimulatedPhone.radians(flaws.rocking) * wave, axis: simd_normalize([1, 1, 0]))
                * simd_quatd(angle: SimulatedPhone.radians(flaws.lean), axis: simd_normalize([1, 0.4, 0]))
        }

        let step = 1e-4
        var positions: [SIMD2<Double>] = [], moved = SIMD3<Double>.zero, last = position(0)
        let readings = SimulatedPhone.samples(duration: clock, rate: rate, attitude: attitude).map { sample in
            let now = position(sample.time), before = position(sample.time - step), after = position(sample.time + step)
            let change = now - last
            last = now
            moved += attitude(sample.time - 0.5 / rate).inverse.act([change.x, change.y, 0])
            positions.append([moved.x, moved.y])
            let acceleration = (after - 2 * now + before) / (step * step)
            let speed = simd_length(after - before) / (2 * step)
            // Accelerating to the right feels the same as gravity pulling to the left.
            let felt = SIMD3(-acceleration.x, -acceleration.y, 0) / TableMouse.gravity + [0, 0, -1]
            let shake = flaws.noise + flaws.roughness * speed
            return TableMouse.Reading(
                timestamp: sample.time,
                acceleration: attitude(sample.time).inverse.act(felt) + flaws.bias
                    + SIMD3(random.normal(), random.normal(), random.normal()) * shake,
                rotationRate: sample.rotationRate + SIMD3(random.normal(), random.normal(), random.normal()) * 0.001
            )
        }
        return (readings, positions)
    }
}

/// Random numbers that are the same on every run.
struct SeededRandom: RandomNumberGenerator {
    var state: UInt64

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// A normally distributed number with a mean of 0 and a standard deviation of 1.
    mutating func normal() -> Double {
        let u = Double.random(in: 1e-12..<1, using: &self), v = Double.random(in: 0..<1, using: &self)
        return (-2 * log(u)).squareRoot() * cos(2 * .pi * v)
    }
}
