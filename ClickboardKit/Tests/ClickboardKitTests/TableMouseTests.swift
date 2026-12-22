@testable import ClickboardKit
import Foundation
import simd
import Testing

@Suite("Table mouse")
struct TableMouseTests {
    typealias Slide = SimulatedTable.Slide

    /// Noisier sensors and a worse table than expected of a real phone.
    static let harsh = SimulatedTable.Flaws(noise: 0.003, bias: [0.02, -0.02, 0.02], lean: 3, rocking: 0.5, roughness: 0.1, twist: 15)

    /// Where the pointer is after each reading, in millimetres to the right and up.
    private func path(_ readings: [TableMouse.Reading], screenRight: SIMD3<Double> = [1, 0, 0]) -> [SIMD2<Double>] {
        var mouse = TableMouse()
        var position = SIMD2<Double>.zero
        return readings.map { reading in
            let movement = mouse.movement(for: reading, screenRight: screenRight, sensitivity: 1000)
            position += [movement.dx, -movement.dy]
            return position
        }
    }

    /// How far off the pointer ends up after sliding `distance` metres in each of 12 directions,
    /// in millimetres, from best to worst.
    private func errors(_ distance: Double, in duration: Double, flaws: SimulatedTable.Flaws) -> [Double] {
        (0..<12).map { index in
            let angle = Double(index) * .pi / 6
            let slide = Slide(distance: SIMD2(cos(angle), sin(angle)) * distance, duration: duration)
            let (readings, positions) = SimulatedTable(flaws: flaws).run([slide], seed: UInt64(index))
            return simd_distance(path(readings).last!, positions.last! * 1000)
        }.sorted()
    }

    @Test("With perfect sensors, the pointer lands where the phone does", arguments: [0.3, 0.6, 1.0])
    func perfect(duration: Double) {
        #expect(errors(0.05, in: duration, flaws: .none).last! < 0.5)
    }

    @Test("Quick strokes land within 4%", arguments: [(0.02, 0.3), (0.05, 0.3), (0.05, 0.6), (0.1, 0.5), (0.1, 1.0)])
    func quickStrokes(distance: Double, duration: Double) {
        #expect(errors(distance, in: duration, flaws: .init()).last! < distance * 1000 * 0.04)
    }

    @Test("With noisy sensors on a bad table, most quick strokes still land within 8%", arguments: [(0.05, 0.3), (0.05, 0.6), (0.1, 0.5)])
    func harshStrokes(distance: Double, duration: Double) {
        #expect(errors(distance, in: duration, flaws: Self.harsh)[6] < distance * 1000 * 0.08)
    }

    @Test("Errors don't build up from one stroke to the next")
    func manyStrokes() {
        var random = SeededRandom(state: 3)
        let slides = (0..<20).map { _ in
            let angle = Double.random(in: 0..<(2 * .pi), using: &random)
            return Slide(distance: SIMD2(cos(angle), sin(angle)) * Double.random(in: 0.01...0.08, using: &random), duration: .random(in: 0.25...0.6, using: &random))
        }
        let (readings, positions) = SimulatedTable().run(slides)
        #expect(simd_distance(path(readings).last!, positions.last! * 1000) < 8)
    }

    @Test("The pointer keeps up during a stroke")
    func latency() {
        let (readings, positions) = SimulatedTable().run([Slide(distance: [0.08, 0], duration: 0.4)])
        // The phone travels at up to 375 mm a second, so 8 mm is about 20 ms.
        for (pointer, phone) in zip(path(readings), positions) {
            #expect(simd_distance(pointer, phone * 1000) < 8)
        }
    }

    @Test("Held sideways, the pointer follows the screen's directions", arguments: [SIMD3<Double>(0, -1, 0), [0, 1, 0]])
    func sideways(screenRight: SIMD3<Double>) {
        let table = SimulatedTable(flaws: .none)
        // Slide towards the right edge of the screen, then towards its top.
        let right = SIMD2(screenRight.x, screenRight.y), top = SIMD2(-right.y, right.x)
        let toRight = path(table.run([Slide(distance: right * 0.05, duration: 0.4)]).readings, screenRight: screenRight).last!
        let toTop = path(table.run([Slide(distance: top * 0.05, duration: 0.4)]).readings, screenRight: screenRight).last!
        #expect(simd_distance(toRight, [50, 0]) < 0.5)
        #expect(simd_distance(toTop, [0, 50]) < 0.5)
    }

    @Test("The pointer doesn't move while the phone lies still", arguments: [SimulatedTable.Flaws(), harsh])
    func stillness(flaws: SimulatedTable.Flaws) {
        var flaws = flaws
        flaws.rocking = 0
        flaws.twist = 0
        let readings = SimulatedTable(flaws: flaws).run([Slide(distance: .zero, duration: 1, rest: 20)]).readings
        #expect(path(readings).allSatisfy { simd_length($0) < 0.5 })
    }

    @Test("Tapping the screen doesn't move the pointer")
    func taps() {
        var readings = SimulatedTable().run([Slide(distance: .zero, duration: 1, rest: 1)]).readings
        for index in readings.indices {
            let time = readings[index].timestamp - 1.2
            guard time >= 0 else { continue }
            // The phone rings for a moment: strongly up and down, and a little sideways.
            let ring = exp(-time / 0.03) * sin(2 * .pi * 35 * time)
            readings[index].acceleration += SIMD3(0.03, -0.02, 0.2) * ring
        }
        #expect(path(readings).allSatisfy { simd_length($0) < 0.5 })
    }

    @Test("Lifting the phone stops the pointer until it lies flat again")
    func lifting() {
        var mouse = TableMouse()
        func feed(_ attitude: @escaping (Double) -> simd_quatd, from start: Double, duration: Double) -> Double {
            var moved = 0.0
            for sample in SimulatedPhone.samples(duration: duration, rate: 100, attitude: attitude) {
                let movement = mouse.movement(
                    for: .init(timestamp: start + sample.time, acceleration: sample.gravity, rotationRate: sample.rotationRate),
                    sensitivity: 1000
                )
                moved += hypot(movement.dx, movement.dy)
            }
            return moved
        }
        let flat = simd_quatd(angle: 0, axis: [1, 0, 0])
        _ = feed({ _ in flat }, from: 0, duration: 0.5)
        #expect(mouse.state == .ready)
        // Raised to 40° in half a second, then held there.
        let lift = feed({ simd_quatd(angle: SimulatedPhone.radians(min($0 / 0.5, 1) * 40), axis: [1, 0, 0]) }, from: 0.51, duration: 1.5)
        #expect(lift < 1)
        #expect(mouse.state == .settling)
        _ = feed({ _ in flat }, from: 2.02, duration: 0.5)
        #expect(mouse.state == .ready)
    }

    @Test("A slow slide may be inaccurate, but the pointer never runs away", arguments: [2.0, 3, 5])
    func slowSlides(duration: Double) {
        for seed in 0..<6 {
            let readings = SimulatedTable().run([Slide(distance: [0.05, 0], duration: duration, rest: 1)], seed: UInt64(seed)).readings
            #expect(path(readings).allSatisfy { simd_length($0) < 150 })
        }
    }

    @Test("Readings that never settle stop the pointer instead of moving it for ever")
    func neverSettling() {
        var random = SeededRandom(state: 5)
        var readings = SimulatedTable().run([Slide(distance: [0.05, 0], duration: 0.4, rest: 10)]).readings
        // After the stroke the table shakes, and a new slope pulls sideways.
        for index in readings.indices where readings[index].timestamp > 0.85 {
            readings[index].acceleration += SIMD3(0.01 + 0.05 * random.normal(), 0.05 * random.normal(), 0)
        }
        let path = path(readings)
        #expect(path.last == path[readings.firstIndex { $0.timestamp > 5 }!])
    }

    @Test("Touching the screen ends a stroke, and the next one works")
    func settling() {
        let table = SimulatedTable()
        var mouse = TableMouse()
        let (readings, _) = table.run([Slide(distance: [0.05, 0], duration: 0.4), Slide(distance: [0, 0.05], duration: 0.4)])
        var position = SIMD2<Double>.zero
        for reading in readings {
            if abs(reading.timestamp - 0.95) < 0.005 { mouse.settle(); position = .zero }
            let movement = mouse.movement(for: reading, sensitivity: 1000)
            position += [movement.dx, -movement.dy]
        }
        #expect(abs(position.y - 50) < 3)
        #expect(abs(position.x) < 5)
    }
}
