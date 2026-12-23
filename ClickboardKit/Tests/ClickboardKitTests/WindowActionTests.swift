import ClickboardKit
import CoreGraphics
import Testing

@Suite("Window positions")
struct WindowActionTests {
    /// A laptop with a menu bar and a Dock, and a larger display to its left that is a little higher.
    private let laptop = CGRect(x: 0, y: 33, width: 1471, height: 830)
    private let desk = CGRect(x: -2560, y: -200, width: 2560, height: 1415)
    private let window = CGRect(x: 100, y: 133, width: 600, height: 400)

    @Test("Halves and fill use the display that has most of the window, without the menu bar and the Dock")
    func halves() {
        func frame(_ action: WindowAction, _ window: CGRect) -> CGRect? { action.frame(for: window, on: [laptop, desk]) }
        #expect(frame(.leftHalf, window) == CGRect(x: 0, y: 33, width: 735, height: 830))
        #expect(frame(.rightHalf, window) == CGRect(x: 736, y: 33, width: 735, height: 830))
        #expect(frame(.topHalf, window) == CGRect(x: 0, y: 33, width: 1471, height: 415))
        #expect(frame(.bottomHalf, window) == CGRect(x: 0, y: 448, width: 1471, height: 415))
        #expect(frame(.fill, window) == laptop)
        #expect(frame(.fill, window.offsetBy(dx: -500, dy: 0)) == desk)
    }

    @Test("Centering keeps the size, unless the window is larger than the display")
    func center() {
        #expect(WindowAction.center.frame(for: window, on: [laptop]) == CGRect(x: 436, y: 248, width: 600, height: 400))
        #expect(WindowAction.center.frame(for: CGRect(x: 0, y: 0, width: 3000, height: 2000), on: [laptop]) == laptop)
    }

    @Test("The next display gets the window in the same place, and a window that fills one fills the other")
    func nextDisplay() throws {
        let next = WindowAction.nextDisplay
        #expect(next.frame(for: laptop, on: [laptop, desk]) == desk)
        #expect(next.frame(for: desk, on: [laptop, desk]) == laptop)
        #expect(next.frame(for: window, on: [laptop]) == nil)
        let moved = try #require(next.frame(for: window, on: [laptop, desk]))
        #expect(desk.contains(moved) && abs(moved.minX - -2386) < 2 && abs(moved.width - 1044) < 3)
    }

    @Test("Without displays nothing moves")
    func noDisplays() {
        #expect(WindowAction.allCases.allSatisfy { $0.frame(for: window, on: []) == nil })
    }
}
