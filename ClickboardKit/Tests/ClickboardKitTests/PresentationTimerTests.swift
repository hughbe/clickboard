import ClickboardKit
import Foundation
import Testing

@Suite("Presentation timer")
struct PresentationTimerTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private func after(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @Test("It counts up, and a pause doesn't count")
    func pausing() {
        var timer = PresentationTimer()
        #expect(timer.text(at: start) == "0:00" && timer.isReset && !timer.isRunning)
        timer.start(at: start)
        #expect(timer.isRunning && !timer.isReset)
        #expect(timer.text(at: after(69.9)) == "1:09")
        // Starting it again changes nothing.
        timer.start(at: after(30))
        #expect(timer.elapsed(at: after(70)) == 70)

        timer.pause(at: after(70))
        #expect(!timer.isRunning && timer.text(at: after(500)) == "1:10")
        timer.pause(at: after(600))
        #expect(timer.elapsed(at: after(600)) == 70)
        timer.start(at: after(1000))
        #expect(timer.text(at: after(1005)) == "1:15")
        #expect(timer.text(at: after(1000 + 3600)) == "1:01:10")
        timer.reset()
        #expect(timer.isReset && timer.text(at: after(5000)) == "0:00")
    }

    @Test("A clock that only knows a date shows the same time")
    func clockDate() {
        for limit in [nil, 1200.0] {
            var timer = PresentationTimer(limit: limit)
            #expect(timer.clockDate == nil)
            timer.start(at: start)
            timer.pause(at: after(100))
            #expect(timer.clockDate == nil)
            timer.start(at: after(500))
            let now = after(560)
            let shown = timer.clockDate.map { abs($0.timeIntervalSince(now)) }
            #expect(shown == timer.remaining(at: now) ?? timer.elapsed(at: now))
        }
    }

    @Test("With a limit it shows the time left, and then the time over")
    func countingDown() {
        var timer = PresentationTimer(limit: 1200)
        #expect(timer.text(at: start) == "20:00")
        timer.start(at: start)
        #expect(timer.text(at: after(0.4)) == "20:00")
        #expect(timer.text(at: after(1)) == "19:59")
        #expect(timer.text(at: after(1199.5)) == "0:01")
        #expect(timer.text(at: after(1200)) == "+0:00")
        #expect(timer.text(at: after(1265)) == "+1:05")
        // Changing the limit during the talk keeps the time that has passed.
        timer.limit = 1800
        #expect(timer.text(at: after(1265)) == "8:55")
        timer.reset()
        #expect(timer.text(at: after(2000)) == "30:00")
    }

    @Test("It says when the end is near, but a short talk doesn't start with a warning", arguments: [
        (1200.0, [(0, 0), (899, 0), (900, 1), (1139, 1), (1140, 2), (1199, 2), (1200, 3), (4000, 3)]),
        (300, [(0, 0), (239, 0), (240, 2), (300, 3)]),
        (60, [(0, 0), (59, 0), (60, 3)]),
    ] as [(Double, [(Double, Int)])])
    func phases(limit: Double, expected: [(Double, Int)]) {
        var timer = PresentationTimer(limit: limit)
        timer.start(at: start)
        for (seconds, phase) in expected {
            #expect(timer.phase(at: after(seconds)).rawValue == phase, "after \(seconds) of \(limit) seconds")
        }
        timer.limit = nil
        #expect(timer.phase(at: after(9999)) == .normal)
    }

    @Test("A saved timer carries on, and damaged text is refused")
    func saving() throws {
        var timer = PresentationTimer(limit: 600)
        #expect(PresentationTimer(rawValue: timer.rawValue) == timer)
        timer.start(at: start)
        timer.pause(at: after(12.25))
        timer.start(at: after(100))
        let restored = try #require(PresentationTimer(rawValue: timer.rawValue))
        #expect(restored == timer && restored.elapsed(at: after(110)) == 22.25)
        #expect(PresentationTimer(rawValue: PresentationTimer().rawValue) == PresentationTimer())
        for text in ["", "1 2", "1 x 3", " nan ", "inf 0 ", "1 2 3 4"] {
            #expect(PresentationTimer(rawValue: text) == nil, "\(text)")
        }
    }

    @Test("Setting the clock back doesn't make the time negative")
    func clockChange() {
        var timer = PresentationTimer()
        timer.start(at: start)
        #expect(timer.text(at: after(-3600)) == "0:00")
    }
}
