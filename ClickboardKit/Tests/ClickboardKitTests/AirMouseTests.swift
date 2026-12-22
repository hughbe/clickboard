@testable import ClickboardKit
import Foundation
import simd
import Testing

@Suite("Air mouse")
struct AirMouseTests {
    typealias Phone = SimulatedPhone

    /// Points per radian, chosen so that turning one degree moves the pointer 10 points.
    static let sensitivity = 10 * 180 / Double.pi

    /// Portrait, and both ways of holding the phone sideways.
    static let screenRights: [SIMD3<Double>] = [[1, 0, 0], [0, -1, 0], [0, 1, 0]]
    static let raises = [-20.0, 0, 30, 60, 90]
    static let rolls = [-30.0, 0, 15, 30]

    private func pointer(after samples: [Phone.Sample], screenRight: SIMD3<Double> = [1, 0, 0]) -> SIMD2<Double> {
        path(of: samples, screenRight: screenRight).last ?? .zero
    }

    /// Where the pointer is after each reading, starting from zero.
    private func path(of samples: [Phone.Sample], screenRight: SIMD3<Double> = [1, 0, 0]) -> [SIMD2<Double>] {
        var airMouse = AirMouse()
        var position = SIMD2<Double>.zero
        return samples.map { sample in
            let reading = AirMouse.Reading(timestamp: sample.time, rotationRate: sample.rotationRate, gravity: sample.gravity)
            let movement = airMouse.movement(for: reading, screenRight: screenRight, sensitivity: Self.sensitivity)
            position += [movement.dx, movement.dy]
            return position
        }
    }

    @Test("A level turn moves the pointer straight across, however the phone is held", arguments: screenRights, raises)
    func turning(screenRight: SIMD3<Double>, raised: Double) {
        for rolled in Self.rolls {
            let hold = Phone.Hold(raised: raised, rolled: rolled, screenRight: screenRight)
            // Turning right is clockwise from above, which is negative around the axis that points up.
            let end = pointer(after: Phone.turn(hold, by: -20, around: [0, 0, 1]), screenRight: screenRight)
            #expect(abs(end.x - 200) < 2, "\(hold)")
            #expect(abs(end.y) < 0.01, "\(hold)")
        }
    }

    @Test("Tilting the screen's top up moves the pointer straight up, however the phone is held", arguments: screenRights, raises)
    func tilting(screenRight: SIMD3<Double>, raised: Double) {
        for rolled in Self.rolls {
            let hold = Phone.Hold(raised: raised, rolled: rolled, screenRight: screenRight)
            let end = pointer(after: Phone.turn(hold, by: 20, around: hold.levelRight), screenRight: screenRight)
            #expect(abs(end.x) < 0.01, "\(hold)")
            #expect(abs(end.y + 200) < 2, "\(hold)")
        }
    }

    @Test("The pointer follows a laser beam from the top of the phone", arguments: rolls)
    func laser(rolled: Double) {
        let hold = Phone.Hold(raised: 0, rolled: rolled)
        // Wander over an area 30° wide and 20° high.
        func attitude(_ time: Double) -> simd_quatd {
            let across = Phone.radians(-15 * sin(1.1 * time)), up = Phone.radians(10 * sin(1.7 * time))
            return simd_quatd(angle: across, axis: [0, 0, 1]) * simd_quatd(angle: up, axis: [1, 0, 0]) * hold.attitude
        }
        let samples = Phone.samples(duration: 12, attitude: attitude)
        for (sample, position) in zip(samples, path(of: samples)) {
            let beam = attitude(sample.time).act([0, 1, 0])
            let spot = SIMD2(atan2(beam.x, beam.y), -asin(beam.z)) * Self.sensitivity
            // 1.5° of a movement 30° wide.
            #expect(simd_distance(position, spot) < 15, "at \(sample.time) s")
        }
    }

    @Test("Slow turns move the pointer, in the same direction as fast ones")
    func slowTurns() {
        // 10° in 10 seconds should still cover at least half the distance.
        let slow = pointer(after: Phone.turn(.init(), by: -10, around: [0, 0, 1], duration: 10))
        #expect(slow.x > 50)
        for duration in [1.0, 5, 10, 20] {
            let end = pointer(after: Phone.turn(.init(), by: 10, around: simd_normalize([0.35, 0, -1]), duration: duration))
            // Slightly under 0.35, because the phone's own level line turns with it.
            #expect(abs(-end.y / end.x - 0.3485) < 0.001, "in \(duration) s")
        }
    }

    @Test("The pointer stays put while the phone is still, although the sensor isn't perfect")
    func stillness() {
        // Core Motion removes most of the gyroscope's drift. This assumes 0.2° a second is left.
        let drift = Phone.radians(0.2)
        let samples = Phone.samples(duration: 10) { _ in Phone.Hold(raised: 30).attitude }.map { sample in
            var sample = sample
            sample.rotationRate += [drift, drift, drift] / 3.0.squareRoot()
            return sample
        }
        // Less than 3 points in 10 seconds, instead of the 20 that the drift would add up to.
        #expect(simd_length(pointer(after: samples)) < 3)
    }

    /// Losses while speeding up and while slowing down are tested apart, because their errors
    /// have opposite signs and would cancel out.
    @Test("Lost readings barely change where the pointer ends up", arguments: [2...8, 8...14, 18...24])
    func lostReadings(lost: ClosedRange<Int>) {
        // A fast flick of 40° in half a second, losing seven of its 31 readings in a row.
        let samples = Phone.turn(.init(), by: -40, around: [0, 0, 1], duration: 0.5)
        let received = samples.enumerated().filter { !lost.contains($0.offset) }.map(\.element)
        #expect(abs(pointer(after: received).x - 400) < 10)
    }

    @Test("The pointer doesn't jump after a long gap, or when readings come out of order")
    func gaps() {
        var airMouse = AirMouse()
        func move(_ time: Double) -> Double {
            airMouse.movement(for: .init(timestamp: time, rotationRate: [0, 0, -1], gravity: [0, 0, -1]), sensitivity: 100).dx
        }
        #expect(move(10) == 0)
        #expect(abs(move(10.1) - 10) < 1e-9)
        #expect(move(15) == 0)
        #expect(move(14) == 0)
        #expect(abs(move(14.1) - 10) < 1e-9)
    }

    @Test("A phone on its side edge, or in free fall, gives no wild movements")
    func undefinedDirections() {
        var airMouse = AirMouse()
        for (index, gravity) in ([[-1, 0, 0], [-0.9999, 0.0141, 0], [0, 0, 0]] as [SIMD3<Double>]).enumerated() {
            let reading = AirMouse.Reading(timestamp: Double(index) / 60, rotationRate: [0, 1, 1], gravity: gravity)
            let movement = airMouse.movement(for: reading, sensitivity: 1000)
            #expect(movement.dx.isFinite && movement.dy.isFinite)
            #expect(abs(movement.dx) < 1 && abs(movement.dy) < 1)
        }
    }
}
