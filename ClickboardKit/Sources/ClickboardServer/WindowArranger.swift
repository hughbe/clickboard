#if os(macOS)
import AppKit
import ApplicationServices
import ClickboardKit

/// Moves and resizes the windows of other apps. This needs Accessibility access.
@MainActor
final class WindowArranger {
    /// Where a window was, and where this class last put it.
    private struct Move {
        var window: AXUIElement
        var original: CGRect
        var latest: CGRect
    }

    /// The windows that can go back, with the latest one last.
    private var moves: [Move] = []

    /// Moves the front window of an app.
    func perform(_ action: WindowAction, inProcess processID: pid_t) throws {
        let app = AXUIElementCreateApplication(processID)
        // An app that doesn't respond would otherwise hold up everything else for several seconds.
        AXUIElementSetMessagingTimeout(app, 1)
        guard let window = try Self.frontWindow(of: app) else { throw NoWindowError() }
        AXUIElementSetMessagingTimeout(window, 1)
        guard let frame = Self.frame(of: window) else { throw NoWindowError() }
        guard Self.value("AXFullScreen", of: window) as? Bool != true else {
            throw HostError("The window is full screen on the Mac. Leave full screen, then try again.")
        }

        let index = moves.firstIndex { CFEqual($0.window, window) }
        // If the user has moved the window since, it goes back to where they put it.
        let move = index.map { moves[$0] }.flatMap { Self.isClose($0.latest, frame) ? $0 : nil }
        if let index { moves.remove(at: index) }

        if action == .restore {
            guard let move else { throw HostError("The window hasn’t been moved from here, so it has no earlier position.") }
            try Self.set(move.original, of: window)
            return
        }
        guard let target = action.frame(for: frame, on: Self.displays()) else {
            if let move { moves.append(move) }
            throw HostError("The Mac has only one display.")
        }
        // Remember the window before moving it, because the app may stop responding halfway.
        moves.append(Move(window: window, original: move?.original ?? frame, latest: frame))
        if moves.count > 50 { moves.removeFirst() }
        try Self.set(target, of: window)
        moves[moves.count - 1].latest = Self.frame(of: window) ?? target
    }

    private static func set(_ target: CGRect, of window: AXUIElement) throws {
        guard isSettable(kAXPositionAttribute, of: window) else { throw HostError("This window can’t be moved.") }
        // The app may limit the size to what fits where the window is now, so set the size again after moving it.
        let canResize = isSettable(kAXSizeAttribute, of: window)
        if canResize { set(kAXSizeAttribute, .cgSize, target.size, of: window) }
        set(kAXPositionAttribute, .cgPoint, target.origin, of: window)
        if canResize { set(kAXSizeAttribute, .cgSize, target.size, of: window) }

        // Some windows can't be that small. Keep them on the display.
        guard let result = frame(of: window),
              let display = displays().first(where: { $0.contains(CGPoint(x: target.midX, y: target.midY)) }) else { return }
        let origin = CGPoint(
            x: max(min(target.minX, display.maxX - result.width), display.minX),
            y: max(min(target.minY, display.maxY - result.height), display.minY)
        )
        if origin != target.origin, result.size != target.size { set(kAXPositionAttribute, .cgPoint, origin, of: window) }
    }

    /// The part of each display that windows can use. Accessibility measures from the top left corner of
    /// the main display, and AppKit from the bottom left one.
    private static func displays() -> [CGRect] {
        let screens = NSScreen.screens
        guard let height = screens.first?.frame.height else { return [] }
        return screens.map { screen in
            let area = screen.visibleFrame
            return CGRect(x: area.minX, y: height - area.maxY, width: area.width, height: area.height)
        }
    }

    // MARK: Accessibility

    /// The window that the user works in, or the frontmost one if the app doesn't say.
    private static func frontWindow(of app: AXUIElement) throws -> AXUIElement? {
        var windows: CFTypeRef?
        if AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows) == .cannotComplete {
            throw HostError("The app in front on the Mac isn’t responding, so its window can’t be moved.")
        }
        let named = [kAXFocusedWindowAttribute, kAXMainWindowAttribute].compactMap { value($0, of: app) }
        for element in named + (windows as? [CFTypeRef] ?? []) where CFGetTypeID(element) == AXUIElementGetTypeID() {
            let element = element as! AXUIElement
            // Finder also lists the desktop, which isn't a window.
            if value(kAXRoleAttribute, of: element) as? String == kAXWindowRole,
               value(kAXMinimizedAttribute, of: element) as? Bool != true { return element }
        }
        return nil
    }

    private static func frame(of window: AXUIElement) -> CGRect? {
        var frame = CGRect.zero
        guard let position = value(kAXPositionAttribute, of: window), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = value(kAXSizeAttribute, of: window), CFGetTypeID(size) == AXValueGetTypeID(),
              AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin),
              AXValueGetValue(size as! AXValue, .cgSize, &frame.size) else { return nil }
        return frame
    }

    private static func isClose(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 2 && abs(a.minY - b.minY) < 2 && abs(a.width - b.width) < 2 && abs(a.height - b.height) < 2
    }

    private static func value(_ attribute: String, of element: AXUIElement) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success ? value : nil
    }

    private static func isSettable(_ attribute: String, of element: AXUIElement) -> Bool {
        var isSettable = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &isSettable) == .success && isSettable.boolValue
    }

    private static func set<Value>(_ attribute: String, _ type: AXValueType, _ value: Value, of element: AXUIElement) {
        guard let value = withUnsafePointer(to: value, { AXValueCreate(type, $0) }) else { return }
        AXUIElementSetAttributeValue(element, attribute as CFString, value)
    }
}
#endif
