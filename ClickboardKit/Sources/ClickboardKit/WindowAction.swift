import CoreGraphics

/// Moves or resizes the front window on the Mac.
public enum WindowAction: String, Codable, Sendable, Hashable, CaseIterable, Identifiable {
    case leftHalf, rightHalf, topHalf, bottomHalf
    /// Fills the display, but leaves the menu bar and the Dock visible.
    case fill
    /// Moves the window to the middle of the display and keeps its size.
    case center
    /// Moves the window to the same place on the next display.
    case nextDisplay
    /// Puts the window back where it was before the first of these actions.
    case restore

    public var id: Self { self }

    public var title: String {
        switch self {
        case .leftHalf: "Left Half"
        case .rightHalf: "Right Half"
        case .topHalf: "Top Half"
        case .bottomHalf: "Bottom Half"
        case .fill: "Fill Screen"
        case .center: "Center"
        case .nextDisplay: "Next Display"
        case .restore: "Previous Size"
        }
    }

    /// The name of an SF Symbol.
    public var symbol: String {
        switch self {
        case .leftHalf: "rectangle.lefthalf.filled"
        case .rightHalf: "rectangle.righthalf.filled"
        case .topHalf: "rectangle.tophalf.filled"
        case .bottomHalf: "rectangle.bottomhalf.filled"
        case .fill: "rectangle.inset.filled"
        case .center: "rectangle.center.inset.filled"
        case .nextDisplay: "display.2"
        case .restore: "arrow.uturn.backward"
        }
    }

    /// What the action does, such as "Moves the window to the left half".
    public var summary: String {
        switch self {
        case .leftHalf, .rightHalf, .topHalf, .bottomHalf: "Moves the window to the \(title.lowercased())"
        case .fill: "Fills the screen with the window"
        case .center: "Centers the window"
        case .nextDisplay: "Moves the window to the next display"
        case .restore: "Puts the window back where it was"
        }
    }

    /// Where the window goes, or `nil` if the action needs another display or an earlier position.
    ///
    /// - Parameters:
    ///   - window: Where the window is.
    ///   - displays: The part of each display that windows can use, without the menu bar and the Dock.
    ///     All rectangles have the same origin, and y grows downwards.
    public func frame(for window: CGRect, on displays: [CGRect]) -> CGRect? {
        func overlap(_ display: CGRect) -> Double {
            let shared = display.intersection(window)
            return shared.isNull ? 0 : shared.width * shared.height
        }
        let displays = displays.sorted { ($0.minX, $0.minY) < ($1.minX, $1.minY) }
        guard let index = displays.indices.max(by: { overlap(displays[$0]) < overlap(displays[$1]) }) else { return nil }
        let display = displays[index]
        let width = (display.width / 2).rounded(.down), height = (display.height / 2).rounded(.down)
        switch self {
        case .leftHalf: return CGRect(x: display.minX, y: display.minY, width: width, height: display.height)
        case .rightHalf: return CGRect(x: display.maxX - width, y: display.minY, width: width, height: display.height)
        case .topHalf: return CGRect(x: display.minX, y: display.minY, width: display.width, height: height)
        case .bottomHalf: return CGRect(x: display.minX, y: display.maxY - height, width: display.width, height: height)
        case .fill: return display
        case .center:
            let size = CGSize(width: min(window.width, display.width), height: min(window.height, display.height))
            return CGRect(
                origin: CGPoint(x: (display.midX - size.width / 2).rounded(), y: (display.midY - size.height / 2).rounded()),
                size: size
            )
        case .nextDisplay:
            guard displays.count > 1 else { return nil }
            let next = displays[(index + 1) % displays.count]
            let x = next.width / display.width, y = next.height / display.height
            return CGRect(
                x: next.minX + (window.minX - display.minX) * x, y: next.minY + (window.minY - display.minY) * y,
                width: window.width * x, height: window.height * y
            ).integral.intersection(next)
        case .restore: return nil
        }
    }
}
