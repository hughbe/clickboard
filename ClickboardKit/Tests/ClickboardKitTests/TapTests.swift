@testable import ClickboardKit
import CoreGraphics
import Foundation
import Testing

@Suite("Taps on the Mac's screen")
struct TapTests {
    private let picture = CGSize(width: 2560, height: 1600)

    @Test("A tap finds the point that is drawn there, however far the picture is zoomed", arguments: [1.0, 2, 6], [0.0, 0.3, 1])
    func findsPoint(zoom: Double, focus: Double) {
        let view = CGSize(width: 390, height: 700)
        let frame = ScreenLayout.frame(for: picture, in: view, zoom: zoom, pointer: CGPoint(x: focus, y: focus))
        var taps = TapLocator()
        var time = 0.0
        for x in stride(from: 5.0, to: view.width, by: 40) {
            for y in stride(from: 5.0, to: view.height, by: 40) {
                time += 10
                let location = CGPoint(x: x, y: y)
                guard let point = taps.point(at: location, in: frame, time: time) else {
                    #expect(!frame.contains(location))
                    continue
                }
                #expect((0...1).contains(point.x) && (0...1).contains(point.y))
                #expect(abs(frame.minX + point.x * frame.width - x) < 0.001 && abs(frame.minY + point.y * frame.height - y) < 0.001)
            }
        }
    }

    @Test("A tap beside the picture has no point, but a drag that leaves it stays at the edge")
    func besidePicture() {
        let frame = CGRect(x: 0, y: 200, width: 400, height: 250)
        #expect(ScreenLayout.point(at: CGPoint(x: 100, y: 100), in: frame) == nil)
        #expect(ScreenLayout.point(at: CGPoint(x: 100, y: 300), in: .zero) == nil)
        #expect(ScreenLayout.nearestPoint(to: CGPoint(x: 100, y: 100), in: frame) == CGPoint(x: 0.25, y: 0))
        #expect(ScreenLayout.nearestPoint(to: CGPoint(x: 900, y: 900), in: frame) == CGPoint(x: 1, y: 1))
        #expect(ScreenLayout.nearestPoint(to: .zero, in: .zero) == .zero)
    }

    @Test("Taps that follow each other quickly click the same point, and others don't")
    func doubleTap() {
        let frame = CGRect(x: 0, y: 0, width: 400, height: 250)
        var taps = TapLocator()
        let first = taps.point(at: CGPoint(x: 100, y: 100), in: frame, time: 1)
        #expect(first == CGPoint(x: 0.25, y: 0.4))
        #expect(taps.point(at: CGPoint(x: 112, y: 95), in: frame, time: 1.3) == first)
        // A triple tap can drift further from the first.
        #expect(taps.point(at: CGPoint(x: 125, y: 95), in: frame, time: 1.6) == first)
        #expect(taps.point(at: CGPoint(x: 125, y: 95), in: frame, time: 2.2) != first)
        #expect(taps.point(at: CGPoint(x: 200, y: 95), in: frame, time: 2.3) == CGPoint(x: 0.5, y: 0.38))
    }

    @Test("Only the last of several places for the pointer is sent, and never across a click")
    func merging() {
        let outbox = Outbox()
        outbox.enqueue(.moveTo(display: 1, x: 0.1, y: 0.1))
        outbox.enqueue(.moveTo(display: 1, x: 0.2, y: 0.2))
        outbox.enqueue(.mouse(button: .left, action: .press))
        outbox.enqueue(.moveTo(display: 1, x: 0.3, y: 0.3))
        outbox.enqueue(.moveBy(dx: 1, dy: 1))
        #expect(outbox.queued == [
            .moveTo(display: 1, x: 0.2, y: 0.2), .mouse(button: .left, action: .press),
            .moveTo(display: 1, x: 0.3, y: 0.3), .moveBy(dx: 1, dy: 1),
        ])
    }
}
